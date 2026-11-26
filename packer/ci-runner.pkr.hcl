packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = "~> 1"
    }
  }
}

variable "region" {
  type = string
}

variable "profile" {
  type    = string
  default = "sorcery-main"
}

variable "git_sha" {
  type = string
}

variable "version" {
  type = string
}

locals {
  # iac's launch role may start only an image of ours that carries this image_family tag
  # (iac tf/environments/main-apne1/base/ci-runners.tf), and magus2's scripts/ci/cloud_runner.py
  # picks the newest one: a rebuild rolls out with no other change.
  image_family  = "ci-runner-x86_64"
  instance_type = "c7i.2xlarge" # the Rust toolchain install and the smoke build want cores
  ami_name      = "${local.image_family}-${var.version}"
  ubuntu_owner  = "099720109477"
}

source "amazon-ebs" "runner" {
  region        = var.region
  profile       = var.profile
  instance_type = local.instance_type
  ssh_username  = "ubuntu"

  # The image keeps no login: Packer's temporary key is removed, and provision.sh disables sshd for
  # every later boot. A runner is reached by nobody; its log is the job log.
  ssh_clear_authorized_keys = true

  ami_name        = local.ami_name
  ami_description = "Sorcery CI runner (magus2 .github/workflows/ci.yml heavy jobs): ${var.version}"

  source_ami_filter {
    owners      = [local.ubuntu_owner]
    most_recent = true

    filters = {
      architecture        = "x86_64"
      name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
  }

  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = 16
    volume_type           = "gp3"
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tags = {
    Name          = local.ami_name
    image_family  = local.image_family
    image_os      = "ubuntu-24.04"
    image_version = var.version
    managed_by    = "packer"
    repo          = "ci-ami"
    source_ami    = "{{ .SourceAMI }}"
    source_name   = "{{ .SourceAMIName }}"
  }

  run_tags = {
    Name       = "packer-${local.ami_name}"
    managed_by = "packer"
    repo       = "ci-ami"
  }
}

build {
  sources = ["source.amazon-ebs.runner"]

  provisioner "file" {
    source      = "files/"
    destination = "/tmp/ci-ami-files"
  }

  provisioner "shell" {
    environment_vars = [
      "CI_AMI_NAME=${local.ami_name}",
      "CI_AMI_VERSION=${var.version}",
      "CI_AMI_GIT_SHA=${var.git_sha}",
      "CI_AMI_SOURCE=${build.SourceAMI}",
      "CI_AMI_SOURCE_NAME=${build.SourceAMIName}",
    ]
    # {{ .Vars }} carries environment_vars: an execute_command without it runs the script with none of them.
    execute_command = "sudo env {{ .Vars }} bash '{{ .Path }}'"
    script          = "scripts/provision.sh"
  }
}
