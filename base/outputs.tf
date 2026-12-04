output "bucket_estado" {
  description = "Bucket donde vive el estado de infra/."
  value       = aws_s3_bucket.estado.bucket
}

output "administradores_estado" {
  description = "Únicos principales que pueden leer o escribir el estado."
  value       = local.administradores_estado
}

output "ecr_repositorio" {
  description = "URL del repositorio de imágenes."
  value       = aws_ecr_repository.imagenes.repository_url
}

output "rol_github" {
  description = "Rol que asume GitHub Actions por OIDC."
  value       = aws_iam_role.github.arn
}

output "tema_alertas" {
  description = "Tema de SNS al que publican las alarmas. Suscríbete con: aws sns subscribe (paso 5 del README)."
  value       = aws_sns_topic.alertas.arn
}

# ─── Lo que esta capa le entrega a infra/ (se guardan con `terraform output -raw`) ───

output "backend_hcl" {
  description = "Contenido de infra/backend.hcl: dónde vive el estado de infra/."
  value       = <<-EOT
    bucket = "${aws_s3_bucket.estado.bucket}"
    region = "${var.region}"
  EOT
}

output "base_tfvars" {
  description = "Contenido de infra/base.auto.tfvars: los datos del proyecto."
  value       = <<-EOT
    proyecto    = "${var.proyecto}"
    region      = "${var.region}"
    entorno     = "${var.entorno}"
    repositorio = "${var.repositorio_github}"
  EOT
}
