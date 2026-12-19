terraform {
  backend "s3" {
    bucket       = "capstone-5-statefile"
    key          = "k8s-gitops-platform/eks/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}



data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
  tags = {
    Project     = "retail-store"
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.21.0"

  name                 = "${var.cluster_name}-vpc"
  cidr                 = var.vpc_cidr
  azs                  = local.azs
  private_subnets      = [for index, az in local.azs : cidrsubnet(var.vpc_cidr, 4, index)]
  public_subnets       = [for index, az in local.azs : cidrsubnet(var.vpc_cidr, 4, index + 4)]
  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true
  enable_dns_support   = true
  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
  tags = local.tags
}

data "aws_ssm_parameter" "ubuntu_eks_ami" {
  name = "/aws/service/canonical/ubuntu/eks/24.04/${var.kubernetes_version}/stable/20261120/amd64/hvm/ebs-gp3/ami-id"
}
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "20.37.1"

  cluster_name                             = var.cluster_name
  cluster_version                          = var.kubernetes_version
  cluster_endpoint_public_access           = true
  cluster_endpoint_private_access          = true
  enable_cluster_creator_admin_permissions = true
  vpc_id                                   = module.vpc.vpc_id
  subnet_ids                               = module.vpc.private_subnets

  eks_managed_node_groups = {
    general = {
      name           = "${var.cluster_name}-general"
      instance_types = var.node_instance_types
      min_size       = 1
      max_size       = 3
      desired_size   = 2
      labels = {
        role = "general"
      }

      ami_id                     = data.aws_ssm_parameter.ubuntu_eks_ami.value
      ami_type                   = "CUSTOM"
      enable_bootstrap_user_data = true

      pre_bootstrap_user_data = <<-EOT
        #!/bin/bash
        snap list amazon-ssm-agent >/dev/null 2>&1 || snap install amazon-ssm-agent --classic
        systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service
      EOT

      iam_role_additional_policies = {
        ssm = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
      }
    }
  }

  tags = local.tags
}
