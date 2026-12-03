# AWS EKS 인프라 구축 및 컨테이너 배포

Terraform으로 AWS 네트워크와 EKS 클러스터를 구축하고, Nginx 기반 웹 애플리케이션의 Docker 이미지를 ECR에 저장한 뒤 EKS에 배포했다. VM에서 AWS API를 통해 인프라와 워크로드를 관리하고, 실제 웹 응답까지 확인했다.

## 구성 환경

- Windows PowerShell, Multipass Ubuntu VM
- AWS 서울 리전, Terraform dev workspace
- VPC, 퍼블릭/프라이빗 서브넷 각 2개, NAT Gateway 1개
- 표준 EKS Managed Node Group, t3.medium 워커 노드 2대
- Docker, ECR, kubectl, IAM, EBS CSI, Pod Identity

```mermaid
flowchart LR
    VM[Ubuntu VM] -->|Terraform| INF[VPC / EKS / IAM]
    VM -->|Docker build and push| ECR[ECR: shop-web]
    VM -->|kubectl| API[EKS API]
    API --> N1[Private EC2 node]
    API --> N2[Private EC2 node]
    ECR -->|Image pull via NAT| N1
    ECR -->|Image pull via NAT| N2
    N1 --> P1[Web Pod]
    N2 --> P2[Web Pod]
```

위 구성은 분산 배치의 개념도이며, replicas=2만으로 서로 다른 노드 배치가 보장되지는 않는다. 노드 장애까지 대비하려면 실제 배치와 topology spread 또는 anti-affinity 설정을 확인해야 한다.

## 수행 과정

| 단계 | 작업 | 확인 사항 |
| --- | --- | --- |
| 1 | 사전 준비 스크립트 실행, dev/prod workspace 구성 | Terraform validate 및 dev 선택 |
| 2 | Terraform plan / apply | VPC, EKS, 워커 노드, ECR 및 권한 생성 |
| 3 | kubeconfig 갱신 | shop-dev context 및 노드 Ready 확인 |
| 4 | 노드와 시스템 Pod 조회 | VPC CNI, CoreDNS, EBS CSI 등의 역할 파악 |
| 5 | Docker 이미지 빌드 및 ECR push | shop-web:v1 이미지 저장 |
| 6 | shop namespace에 Deployment 생성 | 웹 Pod 2개 실행 및 이미지 pull 확인 |
| 7 | port-forward와 curl로 접속 | 쇼핑몰 v1 웹 응답 확인 |
| 8 | 테스트 Deployment 삭제 | namespace와 ECR, 인프라는 다음 실습용으로 유지 |

## 주요 명령어

기존 실습용 Terraform 코드와 AWS 인증이 준비된 VM에서 실행하는 재현용 명령이다. 이 저장소의 기존 S3 Terraform 코드를 EKS 코드로 사용하는 것은 아니다.

```bash
cd ~/shop-eks
aws sts get-caller-identity --region ap-northeast-2
terraform workspace select dev
terraform plan -var-file=dev.tfvars
terraform apply -var-file=dev.tfvars

aws eks update-kubeconfig --name shop-dev --region ap-northeast-2 --alias shop-dev
kubectl config current-context
kubectl get nodes -o wide
kubectl get pods -A -o wide

REPO=$(terraform output -raw ecr_repo_url)
cd ~/shop-web
docker build -t shop-web:v1 .
aws ecr get-login-password --region ap-northeast-2 | docker login --username AWS --password-stdin "${REPO%%/*}"
docker tag shop-web:v1 "$REPO:v1"
# v1이 아직 없는 신규 저장소에서만 push
docker push "$REPO:v1"

kubectl create namespace shop --dry-run=client -o yaml | kubectl apply -f -
kubectl -n shop create deployment shop-web --image="$REPO:v1" --replicas=2
kubectl -n shop rollout status deployment/shop-web --timeout=300s
kubectl -n shop get pods -o wide
kubectl -n shop describe pod -l app=shop-web
```

웹 접속 확인: 첫 번째 터미널에서 `kubectl -n shop port-forward deployment/shop-web 8080:80`을 실행하고, 다른 VM 터미널에서 `curl -f http://127.0.0.1:8080`을 실행한다. 확인 후 Ctrl+C로 포워딩을 종료한다.

## AWS 콘솔 확인 항목

| 콘솔 | CLI와 비교할 항목 |
| --- | --- |
| VPC | 서브넷, NAT, IGW, 라우팅 테이블 |
| EKS > shop-dev | 클러스터 상태, 노드 그룹, 애드온 |
| EC2 > Instances | workers 노드의 프라이빗 IP와 kubectl get nodes -o wide 결과 |
| ECR > Private repositories | shop-dev/shop-web의 v1 태그와 Image URI |
| EKS > Resources | Deployment, Pod, 컨테이너 이미지 |

콘솔과 CLI의 비교는 학습 확인 항목이며, 모든 콘솔 화면의 개별 확인 기록을 확보한 것은 아니다.

## 트러블슈팅

| 문제 | 조치 |
| --- | --- |
| Terraform Provider 설치 중 Multipass VM Unknown | 호스트 C 드라이브 여유 공간 부족 확인, 불필요 VM 삭제 후 접속 복구 |
| Dockerfile cannot be empty | 실습 원본에서 Dockerfile 및 관련 파일 복구, 이미지 재빌드 |
| AWS CLI NoRegion | ap-northeast-2 리전 설정 및 인증 확인 |
| kubectl / Helm 미설치 | 필요한 CLI 준비 및 EKS 연결 확인 |

## 결과 및 운영 관점

EC2 노드 2대 Ready, ECR v1 이미지 업로드, 웹 Pod 2개 실행 및 curl 응답을 확인했다. 테스트 Deployment를 삭제하고 다음 단계에 필요한 인프라를 유지했다. ALB를 통한 외부 공개, 실제 장애 조치 테스트, 영속 볼륨 및 Helm 롤백 검증은 이 기록의 완료 범위가 아니다.

EKS, EC2, NAT Gateway 등은 유지 중 비용이 발생한다. 실습 종료 시 dev workspace와 관리 대상 리소스를 확인한 뒤 Terraform destroy를 수행하고 AWS 콘솔에서 잔여 리소스를 확인해야 한다. 종료 여부는 아직 검증하지 않았다. Terraform state, 인증 정보, 실제 계정 ID 및 공인 IP는 저장소에 포함하지 않는다.
