# CineMatch AI | 최종 구축·운영 기술보고서

**프로젝트:** AWS EKS 기반 AI 영화 추천 서비스 구축 및 운영  
**기준:** 2026년 12월 10일 최종 검증 (발표 예정 12월 11일)  
**담당:** 진승호 — Web 개발, 공용 EKS/VPC, 외부 접속, 모니터링·로그·장애 대응  
**협업:** 박소연 — AI 추천, IAM/Bedrock, Argo CD / 공동 — 영화 취향 월드컵 및 통합 검증

> 이 문서는 기존 기술문서와 발표 대본을 합친 최종본이다. 처음부터 끝까지 무엇을 구축했는지, 왜 그렇게 구성했는지, 실제 검증 결과와 남은 과제를 한 번에 확인할 수 있도록 정리했다. 확인된 수치와 실험 의도는 구분하며, 발표용 사진 선정표도 포함한다.

## 1. 프로젝트 개요

### 1.1 목표 및 결과

영화 검색, 자연어 AI 추천, 영화 취향 월드컵을 제공하는 서비스를 개발하고 AWS EKS 환경으로 이관했다. 단순히 웹사이트를 만드는 데 그치지 않고 **컨테이너 이미지 경량화 → 서비스 배포 → Git 기반 변경 관리 → 지표·로그 관측 → 장애 재현과 복구 → 운영 설정 보존**까지 경험하는 것이 핵심이다.

| 핵심 성과 | 확인 결과 |
|---|---|
| 서비스 통합 | Web·AI·Worldcup 3개 서비스, 검색·추천·월드컵 정상 |
| 이미지 경량화 | Web 1.67GB → 205MB, Worldcup 1.67GB → 202MB |
| 보안 검사 | 각 서비스 HIGH+CRITICAL 403 → 54건 |
| 부하 검증 | 영화 조회 1,160건 성공, 평균 65.83ms |
| GitOps | Web v2 → v3 → v2 → v3, PR 기반 배포·롤백 |
| 장애 대응 | 404·500, CPU throttling, Pod 자동 복구, 알림 발생 및 해제 관측 |
| 운영 설정 복구 | Grafana 재시작 후 대시보드·CloudWatch 데이터 소스 재구성, 실제 트래픽 재검증 |
| 최종 상태 | 3개 서비스 READY, 20건 요청 HTTP 2xx 100%, 서버 오류 0건 (최근 15분) |

### 1.2 내가 담당한 부분

- Web UI와 영화 검색 기능, AI 및 Worldcup 연결을 개발하고 Web·Worldcup 이미지를 최적화했다.
- 공용 EKS 환경, 외부 Web 접속 및 내부 서비스 통신을 구성하고 실제 운영 상태를 확인했다.
- Prometheus·Grafana 기반 인프라 관측에 Fluent Bit·CloudWatch 로그를 추가해 통합 운영 대시보드를 구성했다.
- 정상 상태와 장애 상태를 비교하고 Kubernetes 복구, Prometheus 알림, 설정 백업 및 재적용을 검증했다.
- GitOps 변경과 롤백은 팀원과 분담해 수행했다. AI 모델 구현과 Bedrock IAM은 팀원 담당이다.

## 2. 시스템 구성

### 2.1 서비스와 네트워크

| 구분 | 구성 | 역할 |
|---|---|---|
| 사용자 진입점 | Internet-facing NLB, TCP 8000 | 외부 요청을 Web으로 전달 |
| movie-web | FastAPI, HTML/JS, 8000 | 검색·화면·AI/게임 프록시 |
| movie-ai | ClusterIP, 8001 | 자연어 추천, Amazon Bedrock Nova Micro 연동 |
| movie-worldcup | ClusterIP, 8002 | 영화 선택 게임, 우승 영화 기반 추천 |
| 영화 데이터 | TMDB 기반 100건 JSON | 검색·게임에 사용하는 데이터 |
| 실행 환경 | 서울 리전, EKS Auto Mode, VPC, 2개 AZ, NAT Gateway | 컨테이너 실행 및 네트워크 |
| 저장·배포 | Docker, ECR, GitHub, Argo CD | 이미지 버전·선언적 배포 관리 |

서비스 요청 흐름: **사용자 → NLB → Web → AI 또는 Worldcup**. AI는 Bedrock을 호출하고 결과를 Web으로 반환한다. AI·Worldcup은 내부 ClusterIP로 연결하며 외부 공개 진입점은 Web으로 제한했다. 관리 화면은 포트포워딩을 이용했다. 승인 CIDR 적용의 실제 범위는 별도 정책 증빙 확인이 필요하다.

### 2.2 운영 구성

| 흐름 | 도구 | 무엇을 확인하는가 |
|---|---|---|
| Kubernetes 지표 | kube-state-metrics, node-exporter, 컨테이너 지표 → Prometheus | 준비 상태, CPU, 메모리, 복제본, 재시작 |
| 애플리케이션 로그 | Pod stdout/stderr → Fluent Bit → CloudWatch Logs | HTTP 상태 코드, 요청 경로, 오류 원문 |
| 통합 화면 | Prometheus + CloudWatch → Grafana | 지표와 로그를 같은 시간대에서 비교 |
| 경보 | PrometheusRule → ALERTS 지표 | 조건 위반 감지, pending/firing 및 정상화 |
| 설정 보존 | Dashboard/Data source JSON·YAML → Kubernetes ConfigMap | Grafana Pod 교체 후 설정 복원 |

네임스페이스: `moviepick`(서비스), `monitoring`(관측), `argocd`(GitOps), `moviepick-logging`(로그 수집). 관측 도구는 서비스와 분리했으며, 애플리케이션 요청 전체를 Prometheus 업무 지표로 계측한 것은 아니다. HTTP 통계는 수집된 로그 기반이다.

## 3. 개발 및 컨테이너 최적화

### 3.1 Web·Worldcup 기능

Web에서 영화 목록·제목 검색·장르 필터와 AI 추천 요청을 연결했다. 월드컵은 브라우저에서 8강부터 결승까지 선택하고 우승 영화 기반 추천을 요청한다. Web v3에서 한글 IME 조합 중 Enter 처리와 영화 제목 공백·대소문자 정규화를 개선했다.

최종 화면에서 추천 3편, 월드컵 결과와 추천 3편, '가방을 든남자' 검색 시 '가방을 든 남자' 1건을 확인했다. Enter 및 장르 필터는 구현했으나 최종 별도 기능 테스트 자료는 미확인이다.

### 3.2 Docker 이미지 개선

v1의 기본 Python 이미지에서 v2의 Python slim 기반으로 변경하고 UID 10001(non-root)로 실행하도록 구성했다. 필요 패키지만 포함해 이미지 크기와 잠재적 공격 표면을 줄이는 작업이다.

| 서비스 | v1 | v2 | 크기 감소율 |
|---|---:|---:|---:|
| Web | 1.67 GB | 205 MB | 약 87.7% |
| Worldcup | 1.67 GB | 202 MB | 약 87.9% |

| Trivy 검사 (각 서비스) | v1 | v2 |
|---|---:|---:|
| HIGH | 397 | 54 |
| CRITICAL | 6 | 0 |
| HIGH + CRITICAL | 403 | 54 |

두 서비스 각각 HIGH+CRITICAL 약 86.6% 감소. 같은 유형의 Docker 크기 표시값을 비교했으며, 압축 전송 크기와는 다르다. CRITICAL 0은 해당 스캔 시점 기준이고 HIGH 54건이 남아 있으므로 취약점이 없는 이미지는 아니다. 동일 조건 빌드 시간 및 digest 원본은 추가 증빙이 필요하다.

### 3.3 ECR 버전 관리

서비스별 ECR 저장소에 v1/v2 태그를 사용하고 Web 개선은 v3로 구분했다. 변경 전 버전을 보존해 이전 이미지로 되돌릴 수 있도록 했다. 최종 운영 버전은 Web v3, AI v2, Worldcup v2이며 이전 배포 기록과 최종 검증에서 확인했다.

## 4. AWS EKS 배포와 GitOps

### 4.1 배포 및 권한

공용 EKS에 세 Deployment와 Service를 구성했다. readiness/health와 CPU·메모리 requests/limits를 설정해 준비된 컨테이너를 확인하고 자원 사용을 관측할 수 있도록 했다. 외부 NLB DNS 초기 조회 문제가 있었으나 재조회 및 /health 정상 응답으로 해결했다.

AI의 AWS 호출 권한은 팀원이 Pod Identity를 통해 분리했다. Web·AI·Worldcup 간 연결은 내부 DNS를 사용하고 API 키 등 민감한 값은 소스와 보고서에 기록하지 않는 것을 협업 기준으로 삼았다.

### 4.2 Git 기반 배포·롤백

GitHub main의 `k8s/` 매니페스트를 Argo CD Application `cinematch-ai`와 연결했다. AppProject 리소스 허용 목록의 ConfigMap 제한 오류를 보완했다. PR 병합 후 팀원이 Manual Sync를 실행하고, 내가 Kubernetes 및 Grafana에서 이미지와 Pod 교체를 확인했다.

| 단계 | Git 이력 | 결과 |
|---|---|---|
| 초기 동기화 | 4258bc0 | Web v2, Synced / Healthy |
| 신규 버전 배포 | PR #5 / 3c864ff | Web v3, 신규 Pod Ready |
| 롤백 | PR #6 / 33883a1 | Web v2, 정상 복구 |
| 최종 배포 | PR #7 / 6bb2aaa | Web v3, Synced / Healthy |

Git의 이미지 태그를 되돌리는 PR 방식으로 롤백했다. 계획서에 나온 `git revert` 명령 자체를 사용한 것은 아니지만 이전 선언 상태로 복귀하는 목표는 충족했다. 최신 revision과 실제 이미지까지 확인해 이전 Sync 성공 표시를 최신 배포 완료로 오인하지 않았다.

**주의:** 자동 Sync 또는 이미지 빌드부터 배포까지의 완전한 CI/CD는 검증 범위가 아니다. 단일 복제본에서 신규 Pod Ready 후 기존 Pod 종료를 관찰했지만 연속 외부 요청 시험은 하지 않아 무중단을 보장할 수 없다. Web 소스 브랜치의 main 병합은 별도 확인이 필요하다.

## 5. 통합 모니터링 및 로그 수집

### 5.1 Prometheus·Grafana

Helm의 kube-prometheus-stack을 `monitoring` 네임스페이스에 설치했다. Prometheus는 지표를 수집·조회하고 Grafana는 그 지표를 사람이 이해하기 쉽게 보여준다. Node CPU와 Memory, Pod CPU와 Memory, 재시작, Deployment 복제본, CPU/Memory requests와 limits 등 계획서 필수 7개 지표를 구성했다.

기존 인프라 대시보드를 발전시켜 아래의 **CineMatch AI | Operations Center**로 통합했다.

| 대시보드 항목 | 주요 내용 | 운영 목적 |
|---|---|---|
| 01 Service Health | 서비스 READY, Node CPU/Memory, 재시작 | 현재 정상 여부 빠르게 판단 |
| 02 Application Health | Web 요청 수, HTTP 2xx 비율, 서버 오류 | 사용자가 체감할 오류 확인 |
| 03 Web Traffic Analysis | 분당 요청량, 상위 경로 | 어디로 요청이 들어오는지 |
| 04 Incident & Stress Lab | CPU throttling, 메모리/limit, 가용 복제본, OOM, 4xx/5xx, 장애 로그 | 리소스 제한·오류 원인 분석 |
| 05 Log Collection | 분당 로그량, 서비스별 로그량 | 로그 수집 정상 여부 |
| 06 Infrastructure Details | CPU/Memory, 재시작, 복제본, requests/limits | 인프라 상세 조사 |
| 07 Log Investigation | HTTP 상태 분포, 최근 오류, 헬스체크를 제외한 로그 | 오류 원문 및 요청 흐름 확인 |

정상 상태에 필요한 01~03, 05를 먼저 보고, 장애 때만 상세 영역을 펼쳐 확인하는 방식으로 구성했다. CPU 단위 mCPU는 코어의 1/1000이다. CPU throttled periods 비율은 CPU 한도 때문에 실행이 제한된 기간의 비율이지 CPU 사용률 자체가 아니다.

### 5.2 Fluent Bit·CloudWatch

Pod가 남기는 표준 출력 로그를 Fluent Bit가 수집해 CloudWatch Logs로 전송하도록 구성했다. 로그 그룹은 `/aws/containerinsights/moviepick/application`, 보존 기간은 7일로 설정했다. 로그 수집과 Grafana 조회는 IAM 역할로 권한을 분리하는 방식이며 정적 AWS 키를 대시보드에 저장하지 않았다.

CloudWatch Logs Insights를 사용해 요청 경로와 HTTP 상태 코드, 서비스별 로그 건수를 조회했다. 실제 Web 요청 통계에서는 반복 health check를 제외했다. 서비스별 전체 로그 집계에는 health check가 포함될 수 있다. 따라서 로그 수는 순 방문자 수가 아니며 HTTP 2xx 비율은 선택한 조회 시간·필터의 결과다.

### 5.3 지표와 로그를 함께 보는 이유

CPU가 증가하면 Prometheus로 자원 상태를 확인하고, 요청 수와 HTTP 오류가 증가했는지는 CloudWatch 로그에서 확인한다. 두 정보를 같은 시간대로 비교하면 단순 자원 부하인지, 잘못된 요청인지, 서버 오류인지를 구분할 수 있다. 404는 요청 경로 오류이고 500은 서버 오류이며, Pod가 READY여도 애플리케이션 오류는 별도로 발생할 수 있음을 실험으로 확인했다.

## 6. 운영 실험 및 장애 대응

실험은 가능한 한 별도의 `movie-lab-*` 리소스를 사용해 실제 서비스 영향을 줄였다. 아래의 시각은 화면에 표시된 KST 기준이며 수치는 화면 또는 이전 기술문서에서 확인한 값이다.

### 6.1 정상 트래픽 부하 시험 (12월 9일)

NLB를 통해 영화 목록 API에 약 2분 동안 요청을 발생시켰다. Bedrock 부하 실험은 아니다.

| 항목 | 결과 |
|---|---:|
| 전체 / 성공 / 실패 | 1,160 / 1,160 / 0 |
| 성공률 | 100% |
| 평균 응답 시간 | 65.83 ms |
| 소요 시간 | 120.13초 |
| 평균 처리량 | 약 9.66 req/s |
| Web Pod CPU | 약 2 → 20 → 2 mCPU |
| 재시작 | 0 |

요청이 증가할 때 Web CPU가 올라가고 실험이 끝나면 내려오는 것을 관찰했다. 이 결과는 해당 조건에서의 안정성을 보여주며 최대 처리량이나 P95/P99, SLA를 증명하지 않는다.

### 6.2 HTTP 404 오류 재현 (12월 10일, 14:20)

- **증상:** 잘못된 경로에 5회 요청해 모두 HTTP 404 응답.
- **관측:** Web 35건 중 30건 HTTP 200, 5건 HTTP 404. 성공률 85.7%, 서버 오류 0건, 3개 서비스 READY.
- **원인:** 존재하지 않는 URL을 의도적으로 호출. 서버 프로세스 자체의 장애는 아님.
- **판단·조치:** 로그에서 요청 경로와 상태 코드를 확인하고 정상 경로로 요청하면 된다. 별도 서버 재시작은 필요하지 않았다.
- **성과:** 사용자가 잘못된 경로를 호출하는 문제와 실제 서버 오류를 구분할 수 있었다.

### 6.3 CPU 제한 및 throttling (14:25)

- **방법:** 격리된 `movie-lab-cpu`에서 CPU 부하를 발생시켰다.
- **관측:** Node CPU 약 5.3% → 7.9%, 별도 실험 Pod CPU 증가(초기 그래프 약 36mCPU), throttled periods 약 80% 수준으로 상승.
- **영향:** 핵심 서비스의 가용 복제본 비율 100%, 재시작 0 관찰.
- **해석:** CPU limit에 의해 실행이 제한되는 현상을 시각화했다. 제한량에 정확히 도달했다는 측정은 아니며 서비스의 실제 지연시간은 별도 계측하지 않았다.
- **재발 방지:** 실서비스에서는 CPU 사용량, throttling, 응답 지연을 함께 비교해 requests/limits의 적정성을 판단한다.

### 6.4 메모리 제한·OOM 실험

`movie-lab-memory`에서 메모리 제한 96Mi를 설정해 메모리 부하 및 재시작 상황을 확인하려 했다.

- **확인:** Restart Count 1, 최종 컨테이너 종료 코드 0.
- **부족한 증거:** lastState의 OOMKilled 사유가 확인되지 않았고, 이전 컨테이너 로그 조회도 실패했다. 따라서 OOMKilled 재현 성공으로 기록하지 않는다.
- **추가 검증:** 실험 중 즉시 `kubectl describe pod`, lastState.terminated.reason, exitCode, restartCount 및 메모리/limit 그래프를 저장해야 한다.
- **조치:** 실험 Pod 삭제 완료.

### 6.5 Pod 자동 복구 및 가용 복제본 변화 (15:31)

- **방법:** 전날 실제 Web Pod 삭제 복구 이후, 별도 Deployment `movie-lab-recovery`를 사용해 준비 지연이 있는 Pod의 삭제·재생성을 재현했다.
- **관측:** 15:31:09 삭제 시작 → 15:31:48 rollout 성공, 약 39초. 기존 Pod가 사라지고 새 Pod가 Pending → ContainerCreating → Running → Ready 1/1로 전환.
- **Grafana:** 가용 복제본 / 원하는 복제본 비율 100% → 0% → 100%.
- **원인·복구:** Deployment/ReplicaSet이 원하는 복제본 수 1을 유지하기 위해 새 Pod를 생성했다. 이후 상태 확인에서 Ready 1/1.
- **해석:** Kubernetes의 선언적 상태 유지와 자동 복구를 직접 확인했다. 39초는 실험 Deployment 기준이고 사용자 서비스 전체의 RTO나 무중단 보장은 아니다.

### 6.6 HTTP 500 및 서버 오류 검증 (15:35)

- **방법:** 격리된 `movie-lab-http` 테스트 서버에 정상 health 요청 5회, 오류 경로 요청 10회 전달.
- **관측:** HTTP 200 5회, HTTP 500 10회. kubectl 로그와 Grafana Server Error Events 10건, CloudWatch Explore 10건을 확인했다.
- **영향:** 실제 Web·AI·Worldcup은 모두 READY. 실험 Pod 오류를 실제 운영 Web의 장애로 해석하면 안 된다.
- **의미:** 서버 오류는 컨테이너 준비 상태만으로 알 수 없으며 애플리케이션 로그가 필요하다는 점을 입증했다.
- **조치:** 테스트 종료 후 포트포워딩과 실험 Pod를 정리했다.

### 6.7 장애 실험 종합

| 실험 | 수치 또는 증거 | 판정 |
|---|---|---|
| 정상 부하 | 1,160건 성공 / 오류 0 | 확인 |
| HTTP 404 | 5건, 2xx 85.7%, 서버 오류 0 | 확인 |
| CPU throttling | 약 80% 제한 기간, 서비스 READY | 확인 |
| 메모리/OOM | 재시작 1, OOM 원인 미확인 | 부분 확인 |
| Pod 복구 | 약 39초, 복제본 비율 100→0→100 | 확인 |
| HTTP 500 | 10건, 로그와 대시보드 일치 | 확인 |

## 7. 알림 규칙 및 장애 자동 감지

### 7.1 PrometheusRule 구성

Prometheus에 조건을 등록해 운영자가 화면을 계속 지켜보지 않아도 규칙 위반을 판단할 수 있도록 했다. 운영용 규칙은 다음과 같다(이전 설정 기록 기준).

| 규칙 | 조건 | 목적 |
|---|---|---|
| CineMatchServiceUnavailable | 가용 복제본이 희망 복제본보다 적은 상태 2분 | 서비스 준비 상태 이상 |
| CineMatchContainerRestart | 10분 동안 재시작 증가 3회 이상, 1분 유지 | 반복 재시작 |
| CineMatchOOMKilled | 마지막 종료 원인이 OOMKilled, 30초 유지 | 메모리 종료 감지 |

OOM 마지막 종료 원인은 이후 상태에 따라 계속 남을 수 있어 실제 발생 시각을 별도로 확인해야 한다. 운영 규칙 리소스 설치는 확인했지만 규칙마다 실제 발생·통지 시험을 수행한 것은 아니다.

### 7.2 실제 알림 발생과 해제

테스트 규칙 `CineMatchLabPodNotReady`와 readiness가 실패하는 별도 Pod로 실험했다.

1. Pod가 0/1 상태가 되어 규칙 조건을 만족.
2. 15:50:30경 `pending` 관측.
3. 15:51:00경 `firing` 관측.
4. readiness 조건을 충족하도록 파일 생성 후 Pod 1/1 READY 확인.
5. Grafana에서 firing count 0 → 1 → 0 확인, 최종 0.
6. 테스트 Pod 삭제.

검증 쿼리:

```promql
count(ALERTS{alertname="CineMatchLabPodNotReady",alertstate="firing"}) or vector(0)
```

**성과:** 이상 감지부터 알림 활성화, 원인 해소 후 알림 해제까지 확인했다. Slack·이메일 등 외부 알림 발송 또는 Alertmanager 수신은 미검증이므로 별도 구현 완료로 기재하지 않는다.

## 8. 설정 백업 및 Grafana 재시작 복구

### 8.1 문제와 해결

Grafana 대시보드를 UI에서만 구성하면 현재 환경의 영속 스토리지 미사용 상태에서는 Pod 교체 시 개별 설정이 사라질 수 있었다. 대시보드 JSON, CloudWatch 데이터 소스 YAML 및 PrometheusRule을 로컬에 백업하고 Kubernetes ConfigMap 기반으로 다시 로드하는 방식으로 보완했다.

| 파일/리소스 | 목적 |
|---|---|
| backup/dashboards/cinematch-operations-final.json | 최종 운영 대시보드 |
| backup/dashboards/cinematch-unified-ops.json | 통합 작업 이전 버전 |
| backup/dashboards/cinematch-eks-monitoring.json | 초기 인프라 대시보드 |
| backup/datasources/cloudwatch.yaml | CloudWatch 데이터 소스 설정 |
| backup/manifests/cloudwatch-datasource.yaml | 데이터 소스를 제공하는 ConfigMap |
| backup/manifests/grafana-cinematch-operations-final.yaml | 최종 대시보드 ConfigMap |
| backup/manifests/grafana-cinematch-unified-ops.yaml | 통합 대시보드 ConfigMap |
| backup/manifests/grafana-cinematch-eks-monitoring.yaml | 인프라 대시보드 ConfigMap |
| backup/manifests/cinematch-alert-rules.yaml | 운영 알림 규칙 |

로컬 작업 위치: `~/moviepick-logging/backup/`. 이전 설정 파일은 복구 자료로 보존하고 이 보고서만 최종 문서로 관리한다. 실행 자산을 문서 정리를 이유로 삭제하지 않는다.

### 8.2 재시작 검증

1. CloudWatch 데이터 소스용 ConfigMap 생성 및 적용.
2. Grafana Deployment를 재시작.
3. rollout 성공, Grafana Pod 3/3 Running 확인.
4. 포트포워딩을 다시 연결해 대시보드 확인.
5. 정상 Web 트래픽 발생 → 요청·상태 코드·로그 집계 정상 표시 확인.

재시작 직후 요청이 없을 때 Web 패널에 N/A/No data가 표시되었으나, 요청을 발생시키자 정상 수치로 돌아왔다. No data는 그 자체로 오류 발생을 뜻하지 않는다. 이 실험은 대시보드·데이터 소스 복구를 입증했으며 Grafana 사용자 계정·모든 UI 설정 또는 Prometheus 역사 데이터의 완전 영속성까지 검증한 것은 아니다.

## 9. 최종 서비스 상태 (12월 10일 16:10경)

조회 범위: Grafana Last 15 minutes. 최종 증빙 화면의 수치이며 장기 SLA가 아니다.

| 항목 | 확인 결과 |
|---|---|
| movie-web / movie-ai / movie-worldcup | 모두 READY |
| Node CPU / Memory | 5.4% / 63.1% |
| Pod restarts | 0 |
| Web 요청 / HTTP 2xx | 20건 / 100% |
| HTTP 200 / 서버 오류 | 20건 / 0건 |
| 주요 Web 경로 | /movies 11, /api/recommend 7, /genres 1, /worldcup 1 |
| 서비스별 수집 로그 | Web 827, AI 277, Worldcup 269 |
| CPU throttling | 최종 화면 0% 수준 |
| Recently collected application logs | 검색·AI 추천 HTTP 200 |

서비스 로그 1,373건에는 health check가 포함될 수 있고 Web 사용자 요청 20건과는 서로 다른 필터다. 최근 서버 오류 패널의 No data는 오류 집계 0 및 정상 로그와 함께 보면 해당 시간 구간에서 오류 로그가 없다는 결과와 일치한다.

## 10. 계획서 대비 수행 평가

평가 기준은 12월 8일 작성한 **MoviePick_AI_공통계획서_최종.html** 및 **MoviePick_AI_진승호_개인별_계획_실습가이드.html**이다. 아래는 담당 역할과 제출 증빙에 대한 자체 점검이며 강사 공식 점수는 아니다.

| 계획 단계 | 계획의 핵심 | 실적 및 평가 |
|---|---|---|
| SYNC 00 / 공용 환경 | 저장소·AWS 리전 합의 | 공용 GitHub, 서울 리전, 단일 EKS로 작업. 충족 |
| SYNC 01 / M01 | 로컬 기능 및 이관 전 분석 | 검색·추천·게임 개발 및 통합 확인. AS-IS 외부 의존성 전체 조사표는 부분 증빙 |
| SYNC 02 / M02~03 | v1/v2, 크기·빌드 시간·보안·ECR | Web/게임 경량화, non-root, Trivy, ECR 버전 확인. 빌드 시간·digest 일괄표 미확인 |
| SYNC 03 / M04 | 공용 EKS, 3개 Deployment 및 Service | 공용 클러스터와 외부 NLB, 내부 서비스 및 Ready 확인. 충족 |
| SYNC 04 / M05 | 통신 및 보안·통합 | AI·월드컵 프록시와 결과 검증. 승인 CIDR·권한 세부 증빙은 별도 확인 필요 |
| SYNC 05 / M06~07 | GitOps, Prometheus/Grafana 필수 7지표 | PR/Manual Sync 및 필수 지표 구성. CloudWatch 통합까지 확장. 충족 |
| SYNC 06 / M08 | 버전 복구·정상/이상 비교·장애 1개 이상 | v2↔v3 PR 롤백, 다수 장애·알림 실험. 목표 초과. OOM 확정 및 AI 개별 장애 증빙 미확인 |
| SYNC 07 / 발표 | 개인 증거, 공동 시연, 제출·비용 정리 | 최종 문서와 사진 연결 완료. PPT·예행연습·팀 승인 후 AWS 정리는 예정 |

### 10.1 평가 결론

**주 담당 목표는 대부분 충분히 달성했고, 모니터링·운영 대응 영역에서는 계획을 넘어섰다.** 계획상 필수 지표 구축 및 한 가지 이상의 장애 재현이 핵심이었으나 지표와 로그 통합, 404/500 구분, CPU 제한, 복제본 감시, 경보 상태 전환, 설정 복구까지 추가 수행했다.

다만 제출 체크리스트의 항목별 증빙 완결성은 별개다. 이미지 빌드시간·digest, AS-IS/TO-BE 상세 조사, 강사 지정 장애 여부, 상대 서비스 개별 조사·인수인계, 외부 알림 및 OOMKilled 원인 증거는 추가 확인 대상이다. 계획의 Git revert 명령 대신 PR로 이전 태그를 복구했다는 점도 구분한다. 최종 발표 및 비용 자원 정리는 아직 예정 단계다.

### 10.2 신입 클라우드 운영 직무 관점

가장 보여주기 좋은 것은 도구 수가 아니라 **정상 상태를 정의하고, 장애를 의도적으로 만들며, 지표와 로그로 증거를 확인한 뒤 정상화를 검증한 과정**이다. 여기에 배포 이전 버전 복구와 운영 설정 백업까지 연결되어 배포 이후의 운영을 이해했다는 점을 설명할 수 있다.

## 11. 발표/PPT 구성 및 사진 증빙 연결

계획서 기준 총 30분 이내(내 파트 약 10분, AI 담당 약 10분, 공동 시연·복구 5분, 질의 5분). 슬라이드는 핵심 한 문장과 숫자 1~3개, 증빙 사진 한두 장 중심으로 구성한다. 아래 파일명은 업로드한 사진과 연결하기 위한 인덱스이며 PPT 자체는 별도 제작 예정이다.

| 장 | 제목 | 화면에 넣을 내용 | 추천 증거 |
|---|---|---|---|
| 01 | 프로젝트 및 역할 | 3개 서비스, AWS 이관, 내가 맡은 운영 | 실제 Web 화면(이전 캡처) |
| 02 | AWS 아키텍처 | NLB→Web→AI/Worldcup, 내부 통신 | 직접 그린 구성도, EKS/NLB 화면 |
| 03 | 이미지 경량화 | 1.67GB→205MB, 취약점 403→54 | Docker·Trivy 전후 비교(이전 캡처) |
| 04 | GitOps 배포·복구 | PR #5~7, v2→v3→v2→v3 | PR/ArgoCD·Pod 교체(이전 캡처) |
| 05 | 통합 관측 | Prometheus 지표 + Fluent Bit/CloudWatch 로그 | E01, E04 |
| 06 | 정상 부하 및 자원 제한 | 1,160건/65.83ms 및 CPU throttling | 기존 부하 시험 결과 + E02 |
| 07 | HTTP 오류 분석 | 404는 잘못된 경로, 500은 별도 서버 오류 | E03, E05 |
| 08 | 자동 복구·알림 | 약 39초, 가용 복제본 100→0→100, firing 0→1→0 | E06, E07 |
| 09 | 설정 재시작 복구 | ConfigMap, Pod 3/3, 실제 요청 검증 | E08, E01 |
| 10 | 성과 및 한계 | 3 READY·20건 전부 정상, 개선 항목 | E01, E09 |

### 11.1 이번에 업로드한 증빙 사진 인덱스

| ID | 사진 또는 화면 | 발표에서 설명할 포인트 |
|---|---|---|
| E01 | image(20261210-071050).webp | 최종 Operations Center: 3 READY, 20건, 100%, 오류 0 |
| E02 | CPU throttled periods 약 80% 및 movie-lab-cpu 그래프(14:25 캡처) | CPU 제한이 발생했지만 핵심 서비스는 준비 상태 유지 |
| E03 | 14:20 HTTP 404 5회 터미널·35건/85.7% 대시보드·200/404 도넛 | 잘못된 URL을 로그와 성공률로 추적 |
| E04 | image(20261210-071134).webp | 서비스별 로그 수집 827/277/269 |
| E05 | image(20261210-063816).webp, image(20261210-063827).webp, image(20261210-063831).webp, image(20261210-063925).webp, image(20261210-064030).png 및 해당 HTTP 500 화면 | 테스트 서버 오류 10건과 CloudWatch/Grafana 집계 일치. 사용 전에 사진 내용으로 최적 두 장 선택 |
| E06 | 15:31 Pod 삭제·watch·Prometheus 가용 복제본 비율 그래프 | 39초 및 100→0→100 |
| E07 | image(20261210-065038).webp, image(20261210-065113).webp, image(20261210-065152).png, image(20261210-065325).webp, image(20261210-065332).png | pending→firing→정상화, Pod READY 복구 및 삭제 |
| E08 | image(20261210-070035).png, image(20261210-070203).png, image(20261210-071201).png | CloudWatch ConfigMap 생성, Grafana rollout 3/3, 백업 파일 목록 |
| E09 | image(20261210-071107).webp, image(20261210-071129).webp | 최종 CPU·메모리 및 HTTP 200 분포, 오류 없음 |
| 참고 | image(20261210-065728).png, image(20261210-070154).png, image(20261210-070223).webp | 규칙/백업 확인, 포트포워딩 재연결, 트래픽 투입 전 화면 |

이전 사진은 파일명이 확정되지 않은 경우 화면의 내용과 시간으로 식별한다. 메모리 실험은 재시작 1 및 OOM 원인 미확인으로 발표 보조 자료에만 사용한다. 사진의 AWS 계정 ID, 내부 IP, 인증 관련 정보와 불필요한 접근 주소는 제출 전에 가린다.

### 11.2 발표용 말하기 대본 (핵심)

“저는 영화 검색 Web과 AWS EKS 배포, 운영 모니터링을 담당했습니다. Docker 이미지 크기와 취약점을 줄이고, ECR에 버전을 관리한 뒤 세 서비스를 EKS에 올렸습니다. GitHub와 Argo CD를 연동해 Web 배포와 이전 버전 복구도 확인했습니다.

배포 이후에는 Prometheus로 자원 상태를, Fluent Bit와 CloudWatch로 애플리케이션 로그를 수집해 Grafana 한 화면으로 통합했습니다. 정상 부하 시험에서는 영화 조회 1,160건이 성공했습니다. 이후 404·500 오류, CPU 제한, Pod 삭제와 알림 발생·해제를 실험해 지표와 로그로 각각의 원인을 구분했습니다.

마지막으로 Grafana 설정을 ConfigMap에 등록하고 재시작한 뒤 실제 요청과 로그가 정상 표시되는 것까지 확인했습니다. 단순히 서비스를 배포하는 것뿐 아니라 장애를 감지하고 복구 여부를 검증하는 운영 과정까지 경험했습니다.”

### 11.3 발표 시연 순서

1. 실제 Web 검색 → AI 추천 → 영화 취향 월드컵 결과를 확인.
2. Grafana Operations Center의 READY, HTTP 성공률 및 실제 요청 로그를 확인.
3. 저장된 404/500, CPU throttling, Pod 복구, 알림 그래프를 보여주며 비교.
4. 배포 Git 기록과 ConfigMap 복구 증거로 마무리.

발표 중 장애나 부하를 다시 발생시키기보다는 저장된 증빙으로 설명한다.

## 12. 인수인계 및 남은 작업

### 12.1 읽기 전용 운영 확인 명령

```bash
kubectl get deployments,pods,svc -n moviepick
kubectl get pods -n monitoring
kubectl get cm -n monitoring -l grafana_dashboard=1
kubectl get cm -n monitoring -l grafana_datasource=1
kubectl get prometheusrule cinematch-alert-rules -n monitoring
kubectl get applications -n argocd
find ~/moviepick-logging/backup -type f
```

### 12.2 향후 개선 및 제출 체크

- [ ] OOMKilled 종료 사유와 이벤트를 실제 발생 시점에 다시 채증.
- [ ] 운영 알림 각각 및 Slack/메일 통지 검증(필요 시).
- [ ] 빌드 시간, digest와 계획서 세부 제출 증빙 보완.
- [ ] 다중 복제본, 배포 중 연속 외부 요청과 지연 백분위수 시험.
- [ ] 최종 PPT 제작, 증빙 사진 마스킹, 팀 발표 예행연습.
- [ ] 발표 및 팀 승인 후 EKS/노드/NLB/NAT/ECR/로그 등 프로젝트 비용 리소스를 확인하고 정리.

AWS 리소스 정리는 발표와 팀 승인 전까지 수행하지 않는다. 로그 보존에는 비용이 발생할 수 있으며 Grafana 설정 백업은 Prometheus 데이터 전체 백업과 다르다.

### 12.3 참고 자료 및 이력

- 원본 계획서: MoviePick_AI_공통계획서_최종.html / MoviePick_AI_진승호_개인별_계획_실습가이드.html
- 기존 기술문서·발표 대본(12월 9일), 12월 10일 실험 터미널 및 Grafana 캡처.
- 공용 저장소: https://github.com/ipilbok0510-rgb/cinematch-ai
- 기술 참고: [Kubernetes 공식 문서](https://kubernetes.io/docs/), [Prometheus 문서](https://prometheus.io/docs/), [Grafana 문서](https://grafana.com/docs/), [CloudWatch Logs 문서](https://docs.aws.amazon.com/AmazonCloudWatch/latest/logs/WhatIsCloudWatchLogs.html), [Argo CD 문서](https://argo-cd.readthedocs.io/).

**최종 결론:** 개발, 배포, 관측, 장애 대응, 운영 설정 복구까지 단계별 검증을 연결했다. 핵심 운영 목표는 달성했으며, 미검증 항목은 추가 증거와 개선 과제로 남긴다.
