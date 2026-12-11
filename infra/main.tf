terraform {
  required_version = ">= 1.11.0"

  # ESTADO REMOTO en el bucket que creó base/.
  #  · bucket y region están en backend.hcl, que se genera desde base/:
  #      terraform -chdir=infra init -backend-config=backend.hcl
  #    Un bloque backend no acepta variables; por eso van aparte.
  #  · use_lockfile: mientras alguien hace plan/apply existe infra/terraform.tfstate.tflock
  #    en el bucket y nadie más puede escribir. No hace falta DynamoDB (Terraform >= 1.11).
  backend "s3" {
    key          = "infra/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# Las credenciales NO están aquí: salen de AWS_PROFILE en tu terminal.
provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Proyecto      = var.proyecto
      Entorno       = var.entorno
      GestionadoPor = "terraform"
      Capa          = "infra"
    }
  }
}

# El repositorio de imágenes lo creó base/. Aquí solo se lee, para darle permiso a la instancia.
data "aws_ecr_repository" "imagenes" {
  name = var.proyecto
}

# El tema de alertas también lo creó base/ (con la suscripción de tu correo). Aquí solo se lee.
data "aws_sns_topic" "alertas" {
  name = "${var.proyecto}-alertas"
}

# Balanceador + servidor + reglas de red + identidad de la máquina + telemetría.
module "servicio" {
  source = "../modules/servicio"

  nombre              = var.proyecto
  entorno             = var.entorno
  tipo_instancia      = var.tipo_instancia
  acceso_cidr         = var.acceso_cidr
  abrir_al_publico    = var.abrir_al_publico
  ecr_repositorio_arn = data.aws_ecr_repository.imagenes.arn

  # A quién avisan las alarmas y qué deben hacer al recibir el aviso.
  tema_alertas_arn = data.aws_sns_topic.alertas.arn
  enlace_runbook   = "https://github.com/${var.repositorio}/blob/main/RUNBOOK.md"
}
