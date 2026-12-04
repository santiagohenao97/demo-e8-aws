# Ninguna salida es un ARN: la salida de terraform apply se ve en pantalla y un ARN trae el ID de la cuenta.

output "url" {
  description = "La entrada del servicio: el balanceador."
  value       = module.servicio.url
}

output "id_instancia" {
  value = module.servicio.id_instancia
}

output "ruta_secretos" {
  value = module.servicio.ruta_secretos
}

output "grupo_registros" {
  description = "Los registros de la app: aws logs tail <grupo>."
  value       = module.servicio.grupo_registros
}

output "alarmas" {
  value = module.servicio.alarmas
}

output "panel" {
  value = module.servicio.panel
}

output "grupo_destino" {
  value = module.servicio.grupo_destino
}
