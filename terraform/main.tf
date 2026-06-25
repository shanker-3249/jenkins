###############################################################################
# main.tf — Root Terraform configuration
# Provider: AWS  |  Region: configurable via variable (default: us-east-1)
###############################################################################

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Remote state in S3 — bucket/key must be bootstrapped once before first apply
  # Run: scripts/bootstrap-state.sh  OR comment out to use local state.
  backend "s3" {
    bucket         = "cloud-deploy-demo-tfstate"   # change to your bucket name
    key            = "prod/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "cloud-deploy-demo-tflock"
    encrypt        = true
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "cloud-deploy-demo"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

###############################################################################
# DATA SOURCES
###############################################################################

# Latest Amazon Linux 2023 AMI (arm64 for t4g instances, cheaper than x86)
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-kernel-*-arm64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Default VPC — avoids requiring a custom VPC for this demo
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

###############################################################################
# SECURITY GROUP
###############################################################################

resource "aws_security_group" "app" {
  name        = "${var.app_name}-sg"
  description = "Allow HTTP inbound and all outbound"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "App port (Node.js)"
    from_port   = var.app_port
    to_port     = var.app_port
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SSH (restrict in production — use SSM instead)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.ssh_allowed_cidrs
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.app_name}-sg" }
}

###############################################################################
# IAM ROLE + INSTANCE PROFILE
###############################################################################

resource "aws_iam_role" "ec2" {
  name               = "${var.app_name}-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  description        = "Role for ${var.app_name} EC2 instance"
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# Managed policy: SSM Session Manager (replaces SSH for production access)
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Managed policy: CloudWatch Agent
resource "aws_iam_role_policy_attachment" "cloudwatch" {
  role       = aws_iam_role.ec2.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# Custom inline policy — least-privilege S3 access for app assets (optional)
resource "aws_iam_role_policy" "app_s3" {
  name = "${var.app_name}-s3-policy"
  role = aws_iam_role.ec2.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadAppBucket"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:ListBucket"]
        Resource = [
          "arn:aws:s3:::${var.app_name}-assets",
          "arn:aws:s3:::${var.app_name}-assets/*"
        ]
      }
    ]
  })
}

resource "aws_iam_instance_profile" "ec2" {
  name = "${var.app_name}-instance-profile"
  role = aws_iam_role.ec2.name
}

###############################################################################
# EC2 INSTANCE
###############################################################################

resource "aws_instance" "app" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = data.aws_subnets.default.ids[0]
  vpc_security_group_ids = [aws_security_group.app.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2.name

  associate_public_ip_address = true

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    delete_on_termination = true
    encrypted             = true
  }

  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    app_name    = var.app_name
    app_port    = var.app_port
    app_version = var.app_version
    environment = var.environment
  })

  # Replace instance when user_data changes (immutable infra pattern)
  user_data_replace_on_change = true

  tags = { Name = "${var.app_name}-server" }

  lifecycle {
    create_before_destroy = true
  }
}

###############################################################################
# ELASTIC IP (stable public address)
###############################################################################

resource "aws_eip" "app" {
  instance = aws_instance.app.id
  domain   = "vpc"
  tags     = { Name = "${var.app_name}-eip" }
}

###############################################################################
# CLOUDWATCH: Basic CPU alarm
###############################################################################

resource "aws_cloudwatch_metric_alarm" "high_cpu" {
  alarm_name          = "${var.app_name}-high-cpu"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 120
  statistic           = "Average"
  threshold           = 80
  alarm_description   = "CPU utilisation > 80% for 4 minutes"
  dimensions          = { InstanceId = aws_instance.app.id }
  tags                = {}
}
