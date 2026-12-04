# ───────────────────────────────────────────────────────────────────────────
# CAPA BASE · se crea UNA vez por proyecto y se queda (cuesta centavos al mes).
#   1. Bucket S3 donde vive el estado de infra/  (versionado, cifrado, privado)
#   2. Repositorio ECR donde viven las imágenes  (etiquetas inmutables)
#   3. Rol que GitHub Actions asume por OIDC     (sin claves guardadas en GitHub)
#   4. Tema de alertas (SNS)                     (a quién avisan las alarmas de infra/)
#
# Su propio estado es LOCAL (base/terraform.tfstate): no puede guardarse en un
# bucket que todavía no existe. Es el problema del huevo y la gallina.
# ───────────────────────────────────────────────────────────────────────────
terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Proyecto      = var.proyecto
      GestionadoPor = "terraform"
      Capa          = "base"
    }
  }
}

data "aws_caller_identity" "yo" {}

# Si entras con SSO o un rol, tu ARN de sesión cambia cada vez; esto da el ARN estable del rol.
data "aws_iam_session_context" "yo" {
  arn = data.aws_caller_identity.yo.arn
}

locals {
  cuenta = data.aws_caller_identity.yo.account_id
  bucket = "${var.proyecto}-tfstate-${local.cuenta}"

  # Quiénes pueden leer y escribir el estado. Nadie más, aunque tenga permisos de administrador.
  administradores_estado = distinct(concat(
    [data.aws_iam_session_context.yo.issuer_arn, "arn:aws:iam::${local.cuenta}:root"],
    var.administradores_estado,
  ))
}

# ═══════════════════════════ 1. ESTADO EN S3 ═══════════════════════════════
resource "aws_s3_bucket" "estado" {
  bucket = local.bucket

  # false: Terraform se niega a borrar el bucket si tiene estados dentro.
  force_destroy = var.permitir_borrar_estado
}

# Cada escritura del estado deja una versión: se puede revisar qué cambió y volver atrás.
resource "aws_s3_bucket_versioning" "estado" {
  bucket = aws_s3_bucket.estado.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "estado" {
  bucket = aws_s3_bucket.estado.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "estado" {
  bucket                  = aws_s3_bucket.estado.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "estado" {
  bucket = aws_s3_bucket.estado.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Las versiones viejas del estado se borran a los 90 días.
resource "aws_s3_bucket_lifecycle_configuration" "estado" {
  bucket = aws_s3_bucket.estado.id
  rule {
    id     = "versiones-viejas"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

# LA POLÍTICA DEL ESTADO. Léela antes de tocar el estado: dice quién puede hacerlo.
data "aws_iam_policy_document" "estado" {
  statement {
    sid       = "SoloConexionCifrada"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.estado.arn, "${aws_s3_bucket.estado.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Deniega a TODO el que no esté en la lista, incluido el rol de GitHub Actions:
  # el pipeline despliega versiones, no cambia infraestructura.
  statement {
    sid       = "SoloAdministradoresDelEstado"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.estado.arn, "${aws_s3_bucket.estado.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = local.administradores_estado
    }
  }
}

resource "aws_s3_bucket_policy" "estado" {
  bucket     = aws_s3_bucket.estado.id
  policy     = data.aws_iam_policy_document.estado.json
  depends_on = [aws_s3_bucket_public_access_block.estado]
}

# ═══════════════════════════ 2. REGISTRO DE IMÁGENES ═══════════════════════
resource "aws_ecr_repository" "imagenes" {
  name = var.proyecto

  # INMUTABLE: v1.4.0 siempre es la misma imagen. Volver a "v1.4.0" vuelve a lo mismo.
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "imagenes" {
  repository = aws_ecr_repository.imagenes.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Conserva las 20 imagenes mas recientes"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 20 }
      action       = { type = "expire" }
    }]
  })
}

# ═══════════════════════════ 3. GITHUB ACTIONS SIN CLAVES ══════════════════
# GitHub firma un token que dice "soy el repo X, entorno Y". AWS lo verifica y entrega
# credenciales de 1 hora. No hay AWS_ACCESS_KEY_ID guardada en ninguna parte.
# Una cuenta solo puede tener UN proveedor con esta URL: si ya existe, se reutiliza.
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.crear_proveedor_oidc ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.crear_proveedor_oidc ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_arn = var.crear_proveedor_oidc ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

data "aws_iam_policy_document" "confianza_github" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Solo ESTE repositorio (con sus ID inmutables) y solo desde el entorno indicado.
    # Ni una copia del repositorio ni otra rama sin ese entorno pueden entrar.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.sujeto_github}:environment:${var.entorno}"]
    }
  }
}

resource "aws_iam_role" "github" {
  name                 = "${var.proyecto}-github-despliegue"
  description          = "GitHub Actions de ${var.repositorio_github}: publica imagenes y despliega"
  assume_role_policy   = data.aws_iam_policy_document.confianza_github.json
  max_session_duration = 3600
}

# Lo mínimo para publicar y desplegar. Nada de Terraform, nada del estado, nada de borrar.
data "aws_iam_policy_document" "permisos_github" {
  statement {
    sid       = "IniciarSesionEnECR"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "PublicarSoloEnEsteRepositorio"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:BatchGetImage", "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer", "ecr:DescribeImageScanFindings",
    ]
    resources = [aws_ecr_repository.imagenes.arn]
  }
  statement {
    sid       = "EncontrarLaInstancia"
    actions   = ["ec2:DescribeInstances", "ssm:DescribeInstanceInformation", "ssm:GetCommandInvocation", "ssm:ListCommandInvocations"]
    resources = ["*"]
  }
  statement {
    sid       = "OrdenarSoloAInstanciasDelProyecto"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${var.region}:${local.cuenta}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Proyecto"
      values   = [var.proyecto]
    }
  }
  statement {
    sid       = "SoloConElDocumentoDeShell"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.region}::document/AWS-RunShellScript"]
  }
}

resource "aws_iam_role_policy" "github" {
  name   = "publicar-y-desplegar"
  role   = aws_iam_role.github.id
  policy = data.aws_iam_policy_document.permisos_github.json
}

# ═══════════════════════════ 4. A QUIÉN AVISAN LAS ALARMAS ═════════════════
# Las alarmas de infra/ publican en este tema; SNS reenvía a quien esté suscrito (un correo).
# Vive en la base porque se queda entre clases: la suscripción se confirma UNA sola vez.
# El correo NO va en ningún archivo (el repositorio es público): se suscribe con la CLI
# (paso 5 del README) y Terraform no lo administra.
# Sin cifrado propio: el mensaje solo dice qué alarma cambió de estado. Si lo cifras con una
# llave de KMS, la llave debe dejar publicar a cloudwatch.amazonaws.com o el aviso no llega.
resource "aws_sns_topic" "alertas" {
  name = "${var.proyecto}-alertas"
}
