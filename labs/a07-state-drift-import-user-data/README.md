# Terraform State · Drift · Import 및 EC2 자동 재현

## 실습 개요

기존에 구축된 AWS 인프라를 Terraform 관리 대상으로 편입하고, 서버 내부에 수동으로 설치했던 Nginx와 웹페이지까지 코드로 재현하는 실습을 진행했다. 인프라의 상태 관리부터 서비스 환경의 재구축까지 경험하는 것을 목표로 했다.

**실습 환경:** Multipass Ubuntu, AWS 서울 리전, AWS CLI, Terraform, Amazon Linux 2023, AWS Systems Manager Session Manager, Nginx.

## 1. State와 Drift

Terraform State는 코드의 리소스 주소와 AWS에 실제로 존재하는 리소스 ID를 연결하는 관리 정보다. VPC 생성, 상태 조회, AWS CLI를 통한 태그 변경, Terraform Plan을 통한 불일치 확인 및 복구 순서로 실습을 구성했다.

```bash
terraform state list
terraform state show aws_vpc.main
VPC_ID=$(terraform output -raw vpc_id)
aws ec2 create-tags --resources "$VPC_ID" --tags Key=Name,Value=shop-drift-demo
terraform plan -refresh-only
terraform plan
terraform apply
```

`plan -refresh-only`는 실제 인프라와 State 사이의 차이를 확인하며, 일반 Plan은 실제 인프라를 코드와 일치시키기 위한 변경 계획을 보여 준다.

## 2. 기존 AWS 인프라 구축 및 Import

AWS CLI를 이용해 Terraform 외부에서 별도의 네트워크와 EC2를 생성했다.

| 구성 | 설정 |
| --- | --- |
| VPC | 10.90.0.0/16 |
| 퍼블릭 서브넷 | 10.90.1.0/24 |
| 인터넷 연결 | Internet Gateway 및 기본 경로 |
| EC2 | t3.micro, Amazon Linux 2023 |
| 보안 그룹 | SSH 미개방, HTTP는 내 IP 허용 |
| 서버 접속 | IAM 인스턴스 프로파일 + SSM |

SSM으로 EC2에 접속해 Nginx를 직접 설치하고 index.html을 작성했다. 브라우저에서 퍼블릭 IP를 통한 웹페이지 접속을 확인한 후 기존 VPC와 EC2를 Terraform State에 등록했다.

```bash
terraform import aws_vpc.imported "$VPC_ID"
terraform import aws_instance.imported "$EC2_ID"
terraform state list
terraform state show aws_instance.imported
```

**검증 결과:** Import 성공, State에 VPC와 EC2 두 리소스 등록 확인.

| State에서 확인 가능한 정보 | State로 가져오지 못하는 정보 |
| --- | --- |
| EC2 ID, AMI, 인스턴스 유형 | 설치된 Nginx 패키지 |
| 퍼블릭·프라이빗 IP | Nginx 내부 설정 파일 |
| 서브넷, 보안 그룹, IAM 프로파일 | 직접 작성한 HTML 파일 |

Import는 기존 서버를 복제하거나 내부 파일을 백업하는 기능이 아니다. 기존 인프라를 관리 대상으로 연결하는 기능이며, 안전한 변경을 위해 실제 구성에 맞는 Terraform 코드도 작성해야 한다.

## 3. 기존 EC2 설정을 코드로 구성

Terraform Console에서 기존 EC2의 퍼블릭 IP와 설정값을 확인하고 웹페이지를 다운로드했다.

```bash
terraform console
# Console: aws_instance.imported.public_ip
# Console 종료 후:
curl -f -o index.html "http://<EC2_PUBLIC_IP>"
```

환경마다 달라지는 AMI, 서브넷, 보안 그룹, IAM 프로파일 값을 변수로 관리했다.

```bash
source import-lab-ids.env
export TF_VAR_ami_id="$AMI_ID"
export TF_VAR_subnet_id="$SUBNET_ID"
export TF_VAR_sg_id="$SG_ID"
export TF_VAR_profile="$PROFILE"
```

AMI와 프로파일 값이 쉘 변수에 없다면 기존 State에서 확인하여 설정한다. Terraform Console에서 변수와 실제 State의 값을 비교하고 EC2 리소스 블록을 보완했다.

```bash
terraform validate
terraform plan
```

**검증 결과:** `No changes. Your infrastructure matches the configuration.` — 기존 인프라와 작성한 코드가 일치함을 확인했다.

## 4. user_data를 활용한 서버 구성 자동화

기존 웹페이지를 별도의 index.html 파일로 관리하고 Terraform의 file() 함수와 EC2 user_data를 이용해 Nginx 설치 및 HTML 배포를 자동화했다.

핵심 EC2 구성 예시:

```hcl
resource "aws_instance" "imported" {
  ami                         = var.ami_id
  instance_type               = "t3.micro"
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [var.sg_id]
  associate_public_ip_address = true
  iam_instance_profile        = var.profile

  tags = {
    Name = "import-ec2"
  }

  user_data = <<-EOF
    #!/bin/bash
    set -e

    dnf install -y nginx

    cat > /usr/share/nginx/html/index.html <<'HTML'
    ${file("${path.module}/index.html")}
    HTML

    systemctl enable --now nginx
  EOF

  user_data_replace_on_change = true
}
```

위 코드는 기존 VPC 선언과 변수 선언을 별도로 유지하는 것을 전제로 한 실습 코드의 핵심 부분이다.

```mermaid
flowchart TD
    A[기존 AWS EC2] --> B[Terraform Import]
    B --> C[State와 코드 일치 확인]
    A --> D[기존 HTML 다운로드]
    D --> E[user_data 및 file 함수]
    C --> E
    E --> F[Terraform Plan]
    F --> G[EC2 교체]
    G --> H[Nginx 자동 설치 및 HTML 배포]
    H --> I[새 IP에서 웹페이지 접속 확인]
```

## 5. 실행 결과

| 확인 항목 | 결과 |
| --- | --- |
| VPC·EC2 Import | 성공 |
| 기존 인프라와 코드 일치 | No changes |
| EC2 교체 Plan | 1 add / 0 change / 1 destroy |
| Terraform Apply | 1 added / 0 changed / 1 destroyed |
| EC2 ID 및 퍼블릭 IP | 변경 확인 |
| 새 EC2 웹페이지 접속 | 성공 |
| Nginx 및 HTML 재현 | 브라우저에서 동일한 페이지 확인 |

기존 EC2에서는 SSM으로 Nginx를 수동 설치했지만, 교체한 EC2에서는 별도 수동 설치 없이 동일한 웹페이지가 표시됐다. 새 인스턴스 내부의 systemctl 상태를 별도로 조회한 결과는 기록하지 않았으며, 외부 HTTP 접속으로 재현을 검증했다.

## 6. 트러블슈팅

| 문제 | 해결 |
| --- | --- |
| AWS CLI NoRegion 오류 | AWS_REGION 및 AWS_DEFAULT_REGION을 서울 리전으로 설정 |
| SessionManagerPlugin is not found | Multipass Ubuntu에 Session Manager Plugin 설치 |
| 기존 EC2의 내부 파일이 State에 포함되지 않음 | HTML 다운로드 및 user_data로 설치·배포 과정 코드화 |

## 실무적 의의

기존 고객 인프라를 삭제하지 않고 Terraform으로 관리 체계에 편입하는 방법을 경험했다. 또한 서버 구성까지 코드로 자동화하면 반복적인 설치 작업과 설정 누락을 줄이고, 장애 발생 시 동일한 서비스 환경을 보다 빠르게 재구축할 수 있다.

실제 운영 환경에서는 EC2 교체에 따른 IP 변경, 서비스 중단, 데이터 백업 및 복구, DNS 또는 로드밸런서 연결을 함께 고려해야 한다. 이번 실습은 단일 정적 웹서버의 재현을 검증한 것으로, 무중단 배포나 데이터 복구를 검증한 것은 아니다.

> 이 문서는 실습 결과 기록이다. AWS 계정 ID, 실제 리소스 ID, 공인 IP, 인증정보 및 State 파일은 공개 문서에서 제외했다. 실제 실습 리소스의 삭제 여부는 별도로 확인해야 한다.
