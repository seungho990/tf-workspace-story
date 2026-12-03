# ECR 이미지 관리와 Kubernetes 배포 방식 비교

EKS에 애플리케이션을 배포할 때 Docker 이미지가 어떤 경로로 전달되는지 정리하고, kubectl 직접 명령, YAML 선언 파일, Helm Chart의 차이를 학습했다. 앞선 EKS 실습에서는 kubectl을 이용한 실제 배포를 완료했으며, 아래 YAML 및 Helm 버전 변경 명령은 교안 기반 재현 예제이다. Helm 배포·롤백 성공을 별도로 확인한 기록은 없다.

## 이미지의 생성과 전달

```mermaid
flowchart LR
    A[Dockerfile + app] -->|build| B[Local image]
    B -->|tag / push| C[ECR]
    C -->|pull| D[EC2 node / containerd]
    D --> E[Pod]
    F[kubectl / YAML / Helm] --> G[EKS API]
    G --> D
```

Dockerfile은 이미지의 제작 명세이고 ECR은 이미지 레지스트리이다. Kubernetes에 이미지 주소를 전달하면 노드의 kubelet과 컨테이너 런타임이 이미지를 준비하고 컨테이너를 실행한다. S3는 코드나 백업 파일의 저장소로 사용할 수 있지만 컨테이너 레지스트리처럼 직접 pull할 수는 없다.

- Tag: v1, v2 등 사람이 사용하는 버전 이름
- Digest: 이미지 매니페스트의 내용 기반 식별자
- Immutable tag: 기존 태그를 다른 이미지로 덮어쓰지 못하도록 제한
- ImagePullPolicy: IfNotPresent는 로컬 캐시가 없을 때 pull, Always는 시작 시 레지스트리에서 digest 확인, Never는 로컬 이미지만 사용

## 배포 방식 비교

| 구분 | kubectl 직접 명령 | YAML | Helm |
| --- | --- | --- | --- |
| 이미지 지정 | --image | Deployment의 image 필드 | values의 repository 및 tag |
| 적용 | create deployment | kubectl apply | helm upgrade --install |
| 변경 | set image | 파일 수정 후 apply | helm upgrade |
| 복구 | rollout undo | 이전 선언 파일 적용 | helm rollback |
| 환경별 설정 | 명령 인수 | 환경별 파일 | 같은 Chart와 환경별 values |

세 방식은 결국 Kubernetes API에 리소스 정의를 전달한다. Helm은 Chart를 렌더링하여 YAML을 만들고 Release 및 Revision을 관리한다. Helm rollback은 DB 데이터 자체를 복구하지 않는다.

## 실습 재현 예제

기존 EKS 클러스터와 ECR 이미지, 올바른 dev workspace가 준비되어 있어야 한다. 아래 방식은 서로 다른 테스트 단계이며 동일한 Deployment를 동시에 관리하지 않는다. 운영 리소스에는 그대로 실행하지 않는다.

```bash
kubectl config current-context
kubectl get nodes
REPO=$(cd ~/shop-eks && terraform output -raw ecr_repo_url)
echo "$REPO"
aws ecr list-images --region ap-northeast-2 --repository-name shop-dev/shop-web
```

### 1. kubectl 직접 배포 (수행 완료)

```bash
kubectl -n shop create deployment shop-web --image="$REPO:v1" --replicas=2
kubectl -n shop rollout status deployment/shop-web
kubectl -n shop get pods -o wide
```

### 2. YAML 선언 방식 (학습 예제)

기존 테스트 Deployment를 먼저 정리한 뒤 새로 생성한다.

```bash
kubectl -n shop delete deployment shop-web --ignore-not-found
kubectl -n shop create deployment shop-web --image="$REPO:v1" --replicas=2 --dry-run=client -o yaml > shop-web.yaml
kubectl apply -f shop-web.yaml
kubectl -n shop rollout status deployment/shop-web
```

YAML의 replicas, selector, template, image 필드가 실제 Pod 생성 조건이 된다. 선언 파일을 Git에서 관리하면 변경 내용을 비교하고 재사용할 수 있다.

### 3. Helm 방식 (학습 예제)

별도의 Helm 실습에서 준비한 ~/shop-helm/shop-chart가 필요하다. Chart 존재 및 values 구조를 확인한 뒤 실행한다.

```bash
cd ~/shop-helm
helm show values ./shop-chart
cat > values-dev.yaml <<EOF
replicaCount: 2
image:
  repository: ${REPO}
  tag: "v1"
EOF
helm lint ./shop-chart -f values-dev.yaml
helm template shop-chart ./shop-chart -n shop -f values-dev.yaml
# YAML 단계에서 만든 실습용 Deployment만 제거
kubectl -n shop delete deployment shop-web --ignore-not-found
helm upgrade --install shop-chart ./shop-chart -n shop -f values-dev.yaml --wait --timeout 5m
helm get values shop-chart -n shop
helm history shop-chart -n shop
kubectl -n shop get deploy -l app.kubernetes.io/instance=shop-chart
```

v2로 업데이트하려면 웹 소스를 수정해 새 이미지를 빌드하고 ECR에 v2 태그로 먼저 push해야 한다. Helm upgrade 시 image.tag를 변경하고, history에서 정상 리비전을 확인하여 rollback한다. 명령줄에서 --set으로 값을 변경하더라도 원본 values 파일은 자동 수정되지 않는다.

## 콘솔 확인 및 장애 진단

- ECR > Private registry > Repositories > shop-dev/shop-web > Images: 태그, Image URI, digest 및 업로드 시간 확인
- EKS > shop-dev > Resources > Workloads > Deployments: 실제 컨테이너 이미지 확인
- EC2 > Volumes: 워커 노드의 루트 EBS 및 추가 PVC 볼륨 확인

```bash
kubectl -n shop get deploy -o wide
kubectl -n shop describe pod
kubectl -n shop get events --sort-by=.lastTimestamp
kubectl get storageclass
kubectl get pvc,pv -A
```

| 증상 | 우선 확인 |
| --- | --- |
| ImagePullBackOff / ErrImagePull | 실제 이미지 주소, 태그 존재 여부, Events |
| 403 / 인증 실패 | 노드 IAM 권한, ECR 정책, 계정 및 리전 |
| i/o timeout | NAT, 라우팅, DNS, 보안 그룹 또는 VPC 엔드포인트 |
| immutable 태그 충돌 | 기존 태그 확인 및 새 태그 사용 |
| Helm 업그레이드 후 이전 이미지 | values와 렌더링된 manifest, 실제 Deployment 이미지 비교 |

## 코드·설정·데이터 분리

| 대상 | 저장 위치 |
| --- | --- |
| 실행 코드와 라이브러리 | ECR 이미지 |
| 환경 설정 | ConfigMap, Helm values |
| API 키 및 비밀번호 | Secrets Manager와 Kubernetes Secret 등 안전한 비밀 관리 체계 |
| 주문·회원 데이터 | RDS / Aurora |
| 업로드, 대용량 파일, 백업 | S3 |
| Pod 영속 데이터 | EBS / EFS |
| 애플리케이션 로그 | CloudWatch 등 로그 저장소 |

일반 gp3 EBS는 AZ에 종속되며 RWO 접근 모드로 한 노드에서 읽고 쓸 수 있다. 여러 노드에서 파일을 공유할 때는 EFS를 검토한다. PVC는 저장 공간 요청이고 PV는 해당 볼륨을 나타내며 StorageClass와 CSI가 동적 생성 및 연결을 지원한다.

## 모니터링 및 CI/CD 운영 개념

Prometheus는 메트릭을 수집하고 시계열 데이터로 저장한다. 장기 보존에는 EBS 같은 영속 블록 스토리지 또는 관리형 Prometheus 등을 검토한다. Grafana는 메트릭을 조회하여 시각화하고 대시보드 설정 등 자체 데이터를 보관한다. Grafana의 설정은 PVC, 코드화된 대시보드, 외부 DB 등으로 유지할 수 있다.

실무 CI/CD에서는 Git 변경을 계기로 CI가 이미지 빌드·테스트·스캔·ECR push를 수행하고, CD가 검증된 이미지 태그나 digest를 EKS에 반영한다. 같은 이미지를 환경별 설정만 달리하여 사용하는 방식이 재현성에 유리하다.

## 학습 범위

이 문서는 실제 수행한 ECR 이미지 업로드와 kubectl 배포를 기반으로 YAML, Helm, 스토리지, 모니터링, CI/CD 운영 개념을 정리한 학습 기록이다. Helm 업그레이드·롤백, OCI Chart 업로드, PVC 생성, Grafana/Prometheus 설치 및 CI/CD 자동화는 이번 기록에서 실제 성공 검증으로 주장하지 않는다.

참고: [Kubernetes Images](https://kubernetes.io/docs/concepts/containers/images/), [Helm Docs](https://helm.sh/docs/), [AWS ECR on EKS](https://docs.aws.amazon.com/AmazonECR/latest/userguide/ECR_on_EKS.html), [Kubernetes Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/).
