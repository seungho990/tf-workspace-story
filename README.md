# AWS Terraform 인프라 구축 및 Atlantis 배포 자동화

AWS 인프라를 콘솔에서 직접 생성하는 방식에서 벗어나, Terraform 코드로 관리하고 GitHub PR을 통해 변경 계획을 검토하는 환경을 구축했다. 개발 환경과 운영 환경을 분리하고, 운영 인프라에 승인되지 않은 변경이 반영되지 않도록 제어하는 데 중점을 두었다.

## 구성 기술

| 기술 | 적용 내용 |
| --- | --- |
| AWS EC2, VPC, S3 | 네트워크 및 서버 구축 실습, 환경별 스토리지 구성 |
| Terraform | IaC, 반복 생성, 환경별 변수, 상태 관리 |
| Git / GitHub | 코드 형상 관리, 브랜치 및 PR 기반 변경 관리 |
| Atlantis / Docker | PR 기반 Terraform Plan 실행 및 승인 조건 검증 |
| Cloudflare Tunnel | 로컬 Ubuntu VM의 Atlantis와 GitHub Webhook 연결 |
| IAM / STS | 실습용 S3 접근 권한 분리 및 임시 자격 증명 사용 |

실습 환경: Windows PowerShell, Multipass Ubuntu VM, Terraform v1.17.2, Docker, AWS 서울 리전.

## 인프라 구성

별도 Terraform 기초 실습에서는 VPC, 퍼블릭·프라이빗 서브넷, Internet Gateway, 라우팅 테이블 및 web/api/ai EC2 인스턴스 3대를 코드로 생성했다. 이 저장소는 이후 진행한 S3 Workspace 및 Atlantis 실습 코드에 해당한다.

하나의 Terraform 코드로 dev와 prod 환경을 구성했다. 환경별 설정은 `dev.tfvars`, `prod.tfvars`로 분리하고, Workspace마다 별도 State를 사용했다.

| 구분 | dev | prod |
| --- | --- | --- |
| 초기 S3 버킷 | app | app, logs |
| 버전 관리 | 미사용 | 활성화 |
| 상태 파일 | dev Workspace | prod Workspace |

`for_each`를 사용해 환경별 버킷을 반복 생성하고, Workspace와 변수 파일의 환경이 일치하지 않을 경우 precondition으로 실행을 차단하도록 구성했다. 로컬 State를 버전 관리가 활성화된 S3 Remote State로 이전했고, dev/prod State가 별도 경로에 저장되는 것을 확인했다. S3 lockfile 설정을 통해 상태 파일의 동시 변경을 방지하도록 구성했다.

## GitHub 기반 인프라 변경 흐름

```mermaid
flowchart TD
    A[GitHub PR] --> B[Webhook]
    B --> C[Cloudflare Tunnel]
    C --> D[Atlantis on Docker]
    D --> E[Terraform Plan]
    E --> F[GitHub PR 결과 확인]
    F --> G{승인 및 병합 가능 여부}
    G -->|조건 미충족| H[Apply 차단]
    G -->|조건 충족| I[Terraform Apply]
    E <--> J[S3 Remote State]
    I --> K[AWS 인프라]
```

Atlantis를 로컬 Ubuntu VM에 Docker 컨테이너로 배포했다. VM의 사설 IP에 GitHub가 직접 접근할 수 없어 HTTPS 터널로 Webhook을 연결했다. 저장소 허용 목록, Webhook Secret, 웹 화면 인증, IAM 역할과 STS 임시 인증정보를 사용했다.

PR에서 운영 환경 버킷을 추가하는 코드를 변경하고 `atlantis plan -p prod`를 실행했다. Atlantis가 Terraform을 실행하고 결과를 PR 댓글 및 상태 검사에 표시하는 것을 확인했다.

## 검증 결과

| 검증 항목 | 결과 |
| --- | --- |
| 환경별 S3 생성 및 State 분리 | 성공 |
| S3 Remote State 이전 | 성공 |
| Atlantis Health Check | HTTP 200 |
| GitHub Webhook 전달 | 성공 |
| PR 기반 prod Plan | 추가 4 / 변경 0 / 삭제 0 |
| GitHub Plan 결과 댓글 및 상태 검사 | 성공 |
| 승인 없이 Apply 요청 | 승인 조건에 의해 차단 |
| 승인 후 실제 Apply | 성공 여부 미검증 |

Plan에서 추가 예정인 리소스는 assets/backup 버킷과 각 버전 관리 설정에 해당한다. 개인 실습으로 승인 차단까지 검증했으며, 승인 후 배포 성공은 검증 범위에 포함하지 않았다.

- [PR #1: assets 버킷 코드 변경](../../pull/1)
- [PR #2: backup 버킷 변경 및 Atlantis 검증](../../pull/2)

## 문제 해결 경험

| 발생 문제 | 해결 과정 |
| --- | --- |
| Atlantis 설정 파일 Permission denied | 설정 파일 읽기 권한 수정, 인증 파일은 소유자만 접근하도록 유지 |
| Webhook HTTP 400 / missing signature | GitHub Webhook Secret 일치 및 PR 관련 이벤트 설정 |
| GitHub API 401 / 404 | 저장소 범위를 제한한 Fine-grained PAT로 교체 |
| 컨테이너 GitHub DNS Timeout | 컨테이너 DNS 지정 후 이름 해석 확인 |
| Apply 승인 조건 오류 | 승인되지 않은 운영 변경을 차단하는 정상 동작임을 확인 |

## 주요 파일

| 파일 | 역할 |
| --- | --- |
| `versions.tf` | Terraform 및 AWS Provider 설정 |
| `variables.tf`, `locals.tf` | 입력 변수, 공통 이름 및 태그 구성 |
| `main.tf` | S3 리소스 및 환경 일치 검사 |
| `terraform.tfvars`, `dev.tfvars`, `prod.tfvars` | 공통 및 환경별 설정 |
| `backend.tf` | S3 Remote State 설정 |
| `atlantis.yaml` | Workspace별 Atlantis 프로젝트 설정 |
| `.gitignore` | 상태 파일 및 인증정보 등 추적 제외 |

## 실습 정리

실습 종료 후 Workspace별 Terraform destroy, Workspace 삭제, Remote State 버킷 비우기 및 삭제, Atlantis와 터널 제거, 실습용 IAM 역할 및 GitHub Webhook·토큰 정리를 진행했다. 리소스 삭제는 실습자의 완료 보고 기준이며, 별도의 과금 확인까지 완료한 것은 아니다.

이 저장소는 실습 기록용이다. 기존 State 백엔드와 인증 환경을 정리했으므로 재실행 시 새로운 State 버킷과 접근 권한을 구성해야 한다. AI 기반 Plan 리뷰(Ep9)는 실습 범위에서 제외했다.

## 배운 점

Terraform을 이용한 인프라 구축뿐 아니라 개발·운영 환경 분리, 상태 파일의 중앙 관리, PR 기반 변경 검토와 승인 제어를 경험했다. 또한 서버 권한, DNS, API 인증, Webhook 연동 오류를 로그 중심으로 확인하고 해결하며 클라우드 인프라 운영에 필요한 장애 대응 과정을 실습했다.
