output "url" {
  description = "La entrada del servicio: el balanceador."
  value       = "http://${aws_lb.servicio.dns_name}"
}

output "id_instancia" {
  value = aws_instance.servidor.id
}

output "ruta_secretos" {
  description = "Prefijo de Parameter Store que la máquina puede leer."
  value       = local.ruta_secretos
}

output "grupo_registros" {
  description = "Grupo de CloudWatch Logs con los registros de la app: aws logs tail <grupo>."
  value       = aws_cloudwatch_log_group.app.name
}

output "alarmas" {
  description = "Nombres de las alarmas: aws cloudwatch describe-alarms --alarm-names <nombre>."
  value       = [aws_cloudwatch_metric_alarm.errores_5xx.alarm_name, aws_cloudwatch_metric_alarm.sin_servidor_sano.alarm_name]
}

output "panel" {
  description = "Nombre del panel de CloudWatch (consola → CloudWatch → Paneles)."
  value       = aws_cloudwatch_dashboard.servicio.dashboard_name
}

output "grupo_destino" {
  description = "Nombre del grupo de destino del balanceador (para describe-target-health)."
  value       = aws_lb_target_group.servidor.name
}
