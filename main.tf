terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
  backend "s3" {
    # Partial config: bucket supplied at init via -backend-config (see backend.hcl.example)
    key            = "swiftbite-infra/terraform.tfstate"
    region         = "eu-north-1"
    encrypt        = true
    dynamodb_table = "swiftbite-terraform-lock"
  }
}
provider "aws" {
  region = var.region
  # profile = "swiftbite-new"   //profile is only needed for local dev, not for GitHub Actions
}

# VPC - 2 AZs (plan only, no apply tonight)
module "vpc" {
  source                       = "terraform-aws-modules/vpc/aws"
  version                      = "5.1.0"
  name                         = "swiftbite-vpc"
  cidr                         = "10.0.0.0/16"
  azs                          = ["${var.region}a", "${var.region}b"]
  public_subnets               = ["10.0.1.0/24", "10.0.2.0/24"]
  private_subnets              = ["10.0.11.0/24", "10.0.12.0/24"]
  database_subnets             = ["10.0.21.0/24", "10.0.22.0/24"]
  create_database_subnet_group = true
  enable_nat_gateway           = true
  single_nat_gateway           = false
  one_nat_gateway_per_az       = true
  tags                         = { Project = "swiftbite" }
}

# EKS - 2 nodes t3.large, plan only
module "eks" {
  source                                   = "terraform-aws-modules/eks/aws"
  version                                  = "20.8.0"
  cluster_name                             = "swiftbite-eks"
  cluster_version                          = "1.32"
  enable_cluster_creator_admin_permissions = true // Allow promise-admin to have ClusterAdmin access to the EKS cluster
  access_entries = {
    promise-admin = {
      principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/promise-admin"
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }
  # EBS CSI addon managed separately below (aws_eks_addon) so IRSA role fit attach — see bottom of file
  cluster_endpoint_public_access       = true
  cluster_endpoint_private_access      = true
  cluster_endpoint_public_access_cidrs = ["0.0.0.0/0"]
  vpc_id                               = module.vpc.vpc_id
  subnet_ids                           = module.vpc.private_subnets
  eks_managed_node_group_defaults = {
    iam_role_additional_policies = {
      AmazonEKS_CNI_Policy               = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
      AmazonEKSWorkerNodePolicy          = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
      AmazonEC2ContainerRegistryReadOnly = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
    }
  }
  eks_managed_node_groups = {
    default = {
      instance_types = ["t3.large"]
      min_size       = 1
      max_size       = 2
      desired_size   = 1
    }
  }
  tags = { Project = "swiftbite" }
}

# RDS Postgres - db.t3.micro, plan only (for prod, data chart goes away)
resource "aws_db_instance" "postgres" {
  identifier                          = "swiftbite-postgres"
  engine                              = "postgres"
  engine_version                      = "15"
  instance_class                      = "db.t3.micro"
  allocated_storage                   = 20
  storage_encrypted                   = true
  backup_retention_period             = 0
  deletion_protection                 = false
  iam_database_authentication_enabled = true
  db_name                             = "swiftbite"
  username                            = "swiftbite_admin"
  password                            = var.db_password
  db_subnet_group_name                = module.vpc.database_subnet_group_name
  vpc_security_group_ids              = [module.vpc.default_security_group_id]
  skip_final_snapshot                 = true
  tags                                = { Project = "swiftbite" }
}

# S3 for frontend assets / Terraform state
resource "aws_s3_bucket" "assets" {
  bucket = "swiftbite-assets-${data.aws_caller_identity.current.account_id}"
  tags   = { Project = "swiftbite" }
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket_public_access_block" "assets" {
  bucket                  = aws_s3_bucket.assets.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}
resource "aws_s3_bucket_versioning" "assets" {
  bucket = aws_s3_bucket.assets.id
  versioning_configuration { status = "Enabled" }
}
# Test Infra Plan - check OIDC for swiftbite-infra

# EBS CSI - IRSA role + addon (separate from module to avoid cycle)
resource "aws_iam_role" "ebs_csi" {
  name = "AmazonEKS_EBS_CSI_DriverRole-swiftbite"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = module.eks.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = { StringEquals = { "${module.eks.oidc_provider}:sub" = "system:serviceaccount:kube-system:ebs-csi-controller-sa", "${module.eks.oidc_provider}:aud" = "sts.amazonaws.com" } }
    }]
  })
  tags = { Project = "swiftbite" }
}
resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}
resource "aws_eks_addon" "ebs_csi" {
  cluster_name                = module.eks.cluster_name
  addon_name                  = "aws-ebs-csi-driver"
  addon_version               = null
  service_account_role_arn    = aws_iam_role.ebs_csi.arn
  resolve_conflicts_on_create = "OVERWRITE"
  depends_on                  = [aws_iam_role_policy_attachment.ebs_csi]
}
