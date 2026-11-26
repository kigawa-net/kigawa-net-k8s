# production-llm の llama.cpp RPC 障害対応

## 構成

LiteLLM の `production-llm` は `kigawa-net-llm` の `vllm-openai-service`（HTTP 80 → 8000）を経由して `llama-server` を呼び出す。llama-server は worker5 の GPU 2 枚と、`llama-rpc-server:50052` が公開する worker3 の GPU 1 枚を使う。llama-server の起動時は init コンテナ `wait-rpc-server` が RPC の TCP 接続を待ち、`fetch-model` がキャッシュ済みのモデルを確認するか、モデルを取得する。

## 兆候の判定

| 兆候 | 確認すること |
| --- | --- |
| RPC の処理停止（wedge） | 障害時刻の RPC ログが `Accepted` 以降進まず、llama-server が RPC 接続やモデルのロードで止まっている。RPC 側が Ready かつ再起動 0 回でも起こる。probe がないため、RPC Pod の Ready はコンテナの起動を示す。 |
| llama-server の crash / hang | 再起動回数、`describe pod` の Last State と終了コード（例: 139）、現在と直前のログを確認する。ログが 0 バイトの場合も記録し、init コンテナ待ち、モデルのロード中、起動後の停止を区別する。startup probe の猶予はメインコンテナ起動から約 60 分。 |
| KV キャッシュ容量超過 | Service が応答していて、長い入力や同時リクエストで失敗する場合は、llama-server のログにコンテキスト長や KV キャッシュ容量に関するエラーがあるか確認する。現構成は 131,072 トークンの KV プールを 2 スロットで共有する。入力・出力トークン数と同時実行数を記録し、短いリクエストで比較する。 |
| Ready な Endpoints が空 | `vllm-openai-service` の EndpointSlice で Ready なアドレスが 0 件なら、llama-server の Ready 状態を確認する。LiteLLM では `Connection error` として見えることがある。 |

## アラートからの切り分け

| アラート | 検知条件 |
| --- | --- |
| `VllmOpenaiServiceUnavailable`（critical） | Service の `/health` 失敗または Ready な Endpoints 0 件が 5 分継続。両系列が欠けている間は、`llama-server` と `vllm-serve` の少なくとも一方が稼働予定で、両 Deployment に Ready レプリカがない状態を同じアラートで検知する。 |
| `LlamaContainerRestarting`（warning） | 同一コンテナで直近 15 分に 2 回以上の再起動がある状態が 2 分継続。単発の再起動後に Service 停止が続く場合は上の critical を起点に、直前ログと終了コードを確認する。 |
| `LlamaServerPodNotReadyLong`（warning） | llama-server Pod の NotReady が 65 分継続。起動時のロード猶予約 60 分を過ぎても復帰しない状態を示す。 |
| `LlamaRpcServerReplicasUnavailable`（critical） | RPC Deployment の利用可能レプリカ 0 件が 5 分継続。 |
| `LlamaRequestsStalled`（warning） | scrape に成功していて処理中のリクエストがあり、直近 5 分の decode と prompt token の増加率がともに 0 の状態が同じ Pod で 15 分継続。 |

モデルのロード中に Service が 5 分以上停止すると、計画作業でも Service の critical は発報し得る。再起動後 10〜30 分で NotReady を警告すると、起動猶予内のロードでも同じ停止について警告が重なる。単発再起動から 5 分未満で復帰した場合や、RPC が停止しても `/health` と Ready が正常のままの場合は、これらの状態監視で検知できないことがある。

### `LlamaRequestsStalled` と scrape 失敗を切り分ける

1. Prometheus の Targets で scrape pool `podMonitor/kigawa-net-llm/llama-server/0` を開き、アラートの Pod と直近の scrape 結果を確認する。クエリは `up{job="kigawa-net-llm/llama-server"}` を使う。
2. `up=1` なら、同じ Pod の `llamacpp:requests_processing` と、`llamacpp:n_decode_total`、`llamacpp:prompt_tokens_total` の 5 分間の増加率をグラフで確認する。どちらかのカウンターが進んでいれば stall の条件は外れる。長い入力の prefill ではカウンター更新が遅れる場合があるため、LiteLLM のタイムアウトと llama-server のログを同時刻で確認する。RPC 停滞が疑われる場合は下記の手順で RPC ログと既存の TCP 接続の状態を採取する。
3. `up=0` なら、既存の `InstanceDown` と `TargetDown` が検知する。Targets のエラーが HTTP 401 なら、下記の port-forward で現行キーを確認し、PodMonitor の Secret 参照とキー更新時刻を照合する。接続エラーやタイムアウトなら、Pod の状態、Prometheus から Pod の HTTP ポートへの到達性、llama-server のログを確認する。
4. ターゲットが表示されない場合は、PodMonitor の `release` ラベル、Pod のセレクターとポート名、Prometheus Operator のイベントやログを確認する。Operator による Secret 参照の解決から本番 scrape までの動作は未検証。初回同期時は Targets に対象 Pod が現れ、`up=1` になることを確認する。`up` 系列自体がない場合、`InstanceDown` と `TargetDown` は発報しない。

## 復旧前に証跡を採取する

Pod を再作成する前に、以下の出力を障害記録に保存する。Pod 一覧から調査対象の名前を選ぶ。直前のコンテナがなければ `--previous` はエラーになるので、その結果も記録する。共有前にログやイベントに含まれる資格情報や利用者データを除く。

```bash
date -u
kubectl --context prod -n kigawa-net-llm get pods -l app=llama-rpc-server -o wide
kubectl --context prod -n kigawa-net-llm get pods -l app=vllm,component=llama-server -o wide

rpc_pod='<llama-rpc-server の Pod 名>'
llama_pod='<llama-server の Pod 名>'

kubectl --context prod -n kigawa-net-llm logs "$rpc_pod" -c rpc-server --timestamps
kubectl --context prod -n kigawa-net-llm logs "$rpc_pod" -c rpc-server --timestamps --previous
kubectl --context prod -n kigawa-net-llm logs "$llama_pod" -c llama-server --timestamps
kubectl --context prod -n kigawa-net-llm logs "$llama_pod" -c llama-server --timestamps --previous
kubectl --context prod -n kigawa-net-llm logs "$llama_pod" -c wait-rpc-server --timestamps
kubectl --context prod -n kigawa-net-llm logs "$llama_pod" -c fetch-model --timestamps
kubectl --context prod -n kigawa-net-llm describe pod "$rpc_pod" "$llama_pod"
kubectl --context prod -n kigawa-net-llm get events --sort-by=.lastTimestamp
kubectl --context prod -n kigawa-net-llm get endpoints vllm-openai-service llama-rpc-server -o wide
kubectl --context prod -n kigawa-net-llm describe endpointslice -l kubernetes.io/service-name=vllm-openai-service
kubectl --context prod -n kigawa-net-llm-proxy logs deployment/litellm --timestamps --since=30m
```

HTTP の確認には `port-forward` と手元の `curl` を使う。llama.cpp イメージには curl が入っていないため、`kubectl exec` での curl はツールが入っている診断用 Pod がある場合の補助手段とする。Service にバックエンドがない間、Service 宛ての port-forward が失敗することも記録する。

### RPC が wedge したときの追加採取

再作成前に RPC Pod で TCP の状態・送受信キューと GPU の使用状況を採取する。採取時刻と Pod 名を記録する。

```bash
date -u
kubectl --context prod -n kigawa-net-llm exec "$rpc_pod" -c rpc-server -- ss -tnp
kubectl --context prod -n kigawa-net-llm exec "$rpc_pod" -c rpc-server -- nvidia-smi
kubectl --context prod -n kigawa-net-llm exec "$rpc_pod" -c rpc-server -- sh -c '
  for comm in /proc/[0-9]*/comm; do
    read -r name < "$comm" || continue
    [ "$name" = rpc-server ] || continue
    stack=${comm%/comm}/stack
    printf "%s\n" "$stack"
    cat "$stack"
    exit $?
  done
  printf "rpc-server PID not found\n" >&2
  exit 1
'
```

`ss` はポート 50052 の接続を確認する。`/proc/<pid>/stack` はカーネルスタックで、取得可否はカーネル設定や権限に依存する。ツールが入っていない、Pod に入れない、権限が足りない場合はエラーを記録し、パッケージ追加や権限変更をせず復旧へ進む。

**稼働中の RPC に定期 HELLO プローブを当てない。** b12199 の RPC サーバーは受け付けた接続を直列に処理する。プローブの接続・切断が推論用の接続と競合し、稼働中のトラフィックに影響し得る。調査時も既存接続の観測には上記の `ss` を使う。[b12199 の RPC 実装](https://github.com/ggml-org/llama.cpp/blob/b12199/ggml/src/ggml-rpc/ggml-rpc.cpp)

b12199 の `GGML_RPC_DEBUG=1` は接続・割り当て・グラフ計算などのデバッグログを有効にする。ログ量が増え、RPC Deployment の設定変更で Pod が再作成されるため、使用する場合は停止を許容できる調査時間帯に限る。[b12199 の RPC ログ設定](https://github.com/ggml-org/llama.cpp/blob/b12199/tools/rpc/README.md#troubleshooting)

### llama-server の `/metrics` を確認する

稼働中の llama-server Pod が返す系列名と stall の判定に使う現在値を確認する。対象の Pod 名を `llama_pod` に設定し、Pod の HTTP ポートをローカルに転送する。Pod を指定すれば、Service の Ready な Endpoints が空でも、Pod が実行中で HTTP を受け付けている場合は確認できる。

```bash
kubectl --context prod -n kigawa-net-llm port-forward --address 127.0.0.1 "pod/$llama_pod" 18000:8000
```

別の Bash 端末で無認証のリクエストを実行し、HTTP 401 を確認する。

```bash
curl -q --noproxy '*' --silent --show-error --max-time 10 \
  --output /dev/null --write-out 'HTTP %{http_code}\n' http://127.0.0.1:18000/metrics
```

Bearer 認証には llama-server が参照する Secret `vllm` の `api-key` を使う。キーは画面に表示せず、curl の標準入力で渡す。障害時に HTTP エラーやタイムアウトが出た場合はその結果も記録し、証跡採取のために復旧を待たせない。採取後は port-forward を停止する。

```bash
(
  set +ax
  set -o pipefail
  unset api_key
  api_key=$(kubectl --context prod -n kigawa-net-llm get secret vllm \
    -o 'jsonpath={.data.api-key}' | base64 --decode) || exit 1
  if [ -z "$api_key" ]; then
    printf 'vllm Secret の api-key を取得できませんでした\n' >&2
    exit 1
  fi
  curl -q --noproxy '*' --fail --silent --show-error --max-time 10 \
    --header @- http://127.0.0.1:18000/metrics <<< "Authorization: Bearer ${api_key}" |
    grep -E '^(# (HELP|TYPE)[[:space:]]|llamacpp:(requests_processing|requests_deferred|n_decode_total|prompt_tokens_total)[[:space:]])'
)
```

採取時刻、Pod 名、イメージとメトリクス出力を記録する。カウンターの進捗は Prometheus の時系列で確認するか、別の時刻に同じ Pod から採取して比較する。

## RPC 障害からの復旧

1. **rpc-server を再作成し、Ready を待つ。** RPC の再作成で既存の llama-server の接続は切断される。rollout が失敗する場合は Pod のログとイベントを採取してエスカレーションする。

   ```bash
   kubectl --context prod -n kigawa-net-llm rollout restart deployment/llama-rpc-server
   kubectl --context prod -n kigawa-net-llm rollout status deployment/llama-rpc-server --timeout=5m
   kubectl --context prod -n kigawa-net-llm get pods -l app=llama-rpc-server -o wide
   ```

2. **新しい RPC Pod の Ready を確認してから、llama-server を再作成する。** Pod 一覧で再作成後の新しい Pod 名を確認し、その Pod が Ready になるまで待つ。初回ダウンロードを含む場合は、経過時間と init コンテナの進捗を確認する。

   ```bash
   kubectl --context prod -n kigawa-net-llm rollout restart deployment/llama-server
   kubectl --context prod -n kigawa-net-llm get pods -l app=vllm,component=llama-server -o wide
   new_llama_pod='<再作成後の llama-server の Pod 名>'
   kubectl --context prod -n kigawa-net-llm wait --for=condition=Ready "pod/$new_llama_pod" --timeout=70m
   ```

3. **Ready な Endpoints と `/health` を確認する。** EndpointSlice に新しい llama-server Pod のアドレスがあり、`Ready: true` であることを確認する。port-forward を起動したまま、別の端末で `curl -fsS --max-time 10 http://127.0.0.1:18000/health` を実行する。

   ```bash
   kubectl --context prod -n kigawa-net-llm describe endpointslice -l kubernetes.io/service-name=vllm-openai-service
   kubectl --context prod -n kigawa-net-llm port-forward svc/vllm-openai-service 18000:http
   ```

4. **LiteLLM 経由で短い推論を実行する。** 次の port-forward を起動し、別の Bash 端末で `production-llm` にアクセスできる LiteLLM キーを非表示で入力する。HTTP 2xx と `choices` 内の応答を確認する。

   ```bash
   kubectl --context prod -n kigawa-net-llm-proxy port-forward svc/litellm-service 14000:http
   ```

   ```bash
   set +x
   read -r -s -p 'LiteLLM API key: ' litellm_key
   printf '\n'
   curl --fail-with-body --silent --show-error --max-time 120 --write-out '\nHTTP %{http_code}\n' \
     --header @- --header 'Content-Type: application/json' \
     --data '{"model":"production-llm","messages":[{"role":"user","content":"Reply with OK."}],"max_tokens":8}' \
     http://127.0.0.1:14000/v1/chat/completions <<< "Authorization: Bearer ${litellm_key}"
   unset litellm_key
   ```

## エスカレーションと再発記録

- RPC が Ready にならない、llama-server のロードが進まない、Ready な Endpoints が戻らない、LiteLLM の推論が失敗する、または同じ停止が再発した場合は、LLM 基盤の担当者へ連絡する。止まった手順と採取済みの証跡を添える。
- 障害の開始・検知・復旧時刻（タイムゾーン付き）、影響範囲、発報したアラート、Pod 名・ノード・イメージ・再起動回数・終了コード、RPC の最後のログ行を記録する。
- 復旧前後の Ready な Endpoints 数、実施した操作と時刻、`/health` と LiteLLM 推論の結果を記録する。KV 超過の疑いがある場合は、入力・出力トークン数、同時実行数、短いリクエストでの再現有無も記録する。
