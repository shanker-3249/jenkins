###############################################################################
# variables.tf
###############################################################################

variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "app_name" {
  description = "Slug used to name all resources"
  type        = string
  default     = "cloud-deploy-demo"
}

variable "environment" {
  description = "Deployment environment (prod | staging)"
  type        = string
  default     = "prod"

  validation {
    condition     = contains(["prod", "staging"], var.environment)
    error_message = "environment must be prod or staging."
  }
}

variable "instance_type" {
  description = "EC2 instance type. t4g.micro is Free-Tier eligible (arm64)"
  type        = string
  default     = "t4g.micro"
}

variable "app_port" {
  description = "Port the Node.js application listens on"
  type        = number
  default     = 3000
}

variable "app_version" {
  description = "Application version tag (injected by CI)"
  type        = string
  default     = "1.0.0"
}

variable "ssh_allowed_cidrs" {
  description = "CIDR blocks allowed to reach port 22. Use SSM in production."
  type        = list(string)
  default     = ["0.0.0.0/0"]  # restrict this in real deployments
}
