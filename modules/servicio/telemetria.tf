# ─── TELEMETRÍA: QUÉ SEÑALES DEJA EL SERVICIO Y QUIÉN SE ENTERA ───
#
#   Señal                          De dónde sale                          Responde
#   Registros (una línea JSON      La app → Docker → CloudWatch Logs      ¿Qué le pasó a ESTA petición?
#   por petición, con su id)
#   Métricas (números por minuto)  El balanceador las publica solo,       ¿Cuántas, qué tan rápido, cuántos errores?
#                                  sin instrumentar nada
#   Alarmas                        Una regla sobre una métrica            ¿Alguien tiene que actuar AHORA?
#   Avisos                         SNS (el tema lo crea base/)            ¿A quién le llega?
#
# Lo que NO se observa: lo que pasa dentro de SQLite y del volumen, el disco y la memoria
# del servidor, ni trazas entre componentes. Ver "Qué NO demuestra" en el README.

# ═══ Registros ═══
# Docker escribe aquí lo que la app imprime (ver GRUPO_REGISTROS en despliegue/contenedor.conf).
# Al destruir el servicio, el grupo y sus registros se borran: guarda la evidencia antes.
resource "aws_cloudwatch_log_group" "app" {
  name              = "/${var.nombre}/${var.entorno}/app"
  retention_in_days = var.dias_registros
}

# ═══ Una métrica que sale de los registros de la app ═══
# Encuentro 10: las métricas del balanceador llegan con unos 3 minutos de retraso, y la alarma
# tardaba ~5 minutos en sonar. Un filtro de métrica cuenta los 5xx directamente en los registros:
# cada línea con "estado" >= 500 suma 1, y el número llega a CloudWatch en segundos.
resource "aws_cloudwatch_log_metric_filter" "errores_app" {
  name           = "${var.nombre}-${var.entorno}-errores-5xx"
  log_group_name = aws_cloudwatch_log_group.app.name
  pattern        = "{ $.estado >= 500 }"

  metric_transformation {
    namespace     = "${var.nombre}/${var.entorno}"
    name          = "Errores5xx"
    value         = "1"
    default_value = "0" # un minuto sin errores publica 0: la alarma vuelve a OK sola
    unit          = "Count"
  }
}

# ═══ Alarma 1: los usuarios reciben errores ═══
# Alerta por un SÍNTOMA que siente el usuario (respuestas 5xx), no por una causa posible (CPU).
# 5xx = falló el servicio. Los 4xx (datos inválidos, sin token, cancha ocupada) son del usuario:
# no despiertan a nadie.
resource "aws_cloudwatch_metric_alarm" "errores_5xx" {
  alarm_name        = "${var.nombre}-${var.entorno}-errores-5xx"
  alarm_description = "Los usuarios reciben errores 5xx de la app: ${var.umbral_errores} o más en un minuto (contados en los registros). Runbook: ${var.enlace_runbook}#alarma-errores-5xx"

  namespace   = aws_cloudwatch_log_metric_filter.errores_app.metric_transformation[0].namespace
  metric_name = aws_cloudwatch_log_metric_filter.errores_app.metric_transformation[0].name
  statistic   = "Sum"
  period      = 60

  # Encuentro 10: basta UN minuto malo (antes eran dos seguidos). Suena antes, a cambio de
  # sonar también por un pico suelto: es una decisión, y se anota en el README.
  evaluation_periods  = 1
  datapoints_to_alarm = 1
  threshold           = var.umbral_errores
  comparison_operator = "GreaterThanOrEqualToThreshold"

  # Sin peticiones no hay dato. "notBreaching" lo cuenta como bueno: esta alarma NO sabe si el
  # servicio está apagado. Para eso está la alarma 2. El silencio no es salud.
  treat_missing_data = "notBreaching"

  alarm_actions = [var.tema_alertas_arn]
  ok_actions    = [var.tema_alertas_arn] # también avisa cuando vuelve a OK: así se verifica el arreglo
}

# ═══ Alarma 2: no queda ningún servidor sano ═══
# El balanceador revisa /salud cada 10 s y publica cuántos destinos pasan.
resource "aws_cloudwatch_metric_alarm" "sin_servidor_sano" {
  alarm_name        = "${var.nombre}-${var.entorno}-sin-servidor-sano"
  alarm_description = "El balanceador no tiene ningún servidor sano: nadie puede usar el servicio. Runbook: ${var.enlace_runbook}#alarma-sin-servidor-sano"

  namespace   = "AWS/ApplicationELB"
  metric_name = "HealthyHostCount"
  dimensions = {
    LoadBalancer = aws_lb.servicio.arn_suffix
    TargetGroup  = aws_lb_target_group.servidor.arn_suffix
  }
  statistic = "Minimum"
  period    = 60

  # Encuentro 10: un minuto sin servidor sano basta (antes, dos). Esta métrica sigue siendo
  # del balanceador: llega con retraso, y no hay forma de acelerarla desde aquí.
  evaluation_periods  = 1
  datapoints_to_alarm = 1
  threshold           = 1
  comparison_operator = "LessThanThreshold"

  # Aquí la falta de datos SÍ es mala: si nadie publica la métrica, no hay forma de saber que está sano.
  treat_missing_data = "breaching"

  alarm_actions = [var.tema_alertas_arn]
  ok_actions    = [var.tema_alertas_arn]
}

# ═══ Panel: el estado de las alarmas, las cuatro señales doradas del balanceador y los errores de los registros ═══
# Lo mismo que leen describe-alarms y aws logs tail, en una sola pantalla.
# Consola de CloudWatch → Paneles → <nombre>-<entorno>.
locals {
  region_actual = data.aws_region.actual.region
  dim_lb        = ["LoadBalancer", aws_lb.servicio.arn_suffix]
}

resource "aws_cloudwatch_dashboard" "servicio" {
  dashboard_name = "${var.nombre}-${var.entorno}"
  dashboard_body = jsonencode({
    widgets = [
      {
        # El estado de las dos alarmas: verde (OK), rojo (ALARM), gris (sin datos).
        type = "alarm", x = 0, y = 0, width = 24, height = 2
        properties = {
          title  = "Alarmas · ¿alguien tiene que actuar ahora?"
          alarms = [aws_cloudwatch_metric_alarm.errores_5xx.arn, aws_cloudwatch_metric_alarm.sin_servidor_sano.arn]
        }
      },
      {
        type = "metric", x = 0, y = 2, width = 12, height = 6
        properties = {
          title   = "Tráfico · peticiones por minuto", region = local.region_actual, view = "timeSeries", period = 60, stat = "Sum"
          metrics = [concat(["AWS/ApplicationELB", "RequestCount"], local.dim_lb, [{ label = "peticiones" }])]
        }
      },
      {
        type = "metric", x = 12, y = 2, width = 12, height = 6
        properties = {
          title = "Errores · respuestas por minuto", region = local.region_actual, view = "timeSeries", period = 60, stat = "Sum"
          metrics = [
            ["${var.nombre}/${var.entorno}", "Errores5xx", { label = "5xx en los registros (la alarma)" }],
            concat(["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count"], local.dim_lb, [{ label = "5xx de la app (balanceador)" }]),
            concat(["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count"], local.dim_lb, [{ label = "5xx del balanceador" }]),
            concat(["AWS/ApplicationELB", "HTTPCode_Target_4XX_Count"], local.dim_lb, [{ label = "4xx (del usuario)" }]),
          ]
          annotations = { horizontal = [{ label = "umbral de la alarma", value = var.umbral_errores }] }
        }
      },
      {
        type = "metric", x = 0, y = 8, width = 12, height = 6
        properties = {
          title = "Latencia · segundos que tarda la app", region = local.region_actual, view = "timeSeries", period = 60
          metrics = [
            concat(["AWS/ApplicationELB", "TargetResponseTime"], local.dim_lb, [{ stat = "p50", label = "p50 (la mitad tarda menos)" }]),
            concat(["AWS/ApplicationELB", "TargetResponseTime"], local.dim_lb, [{ stat = "p90", label = "p90" }]),
            concat(["AWS/ApplicationELB", "TargetResponseTime"], local.dim_lb, [{ stat = "p99", label = "p99 (los más lentos)" }]),
          ]
        }
      },
      {
        type = "metric", x = 12, y = 8, width = 12, height = 6
        properties = {
          title = "Saturación y salud · servidores sanos", region = local.region_actual, view = "timeSeries", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", aws_lb_target_group.servidor.arn_suffix, "LoadBalancer", aws_lb.servicio.arn_suffix, { stat = "Minimum", label = "sanos" }],
            ["AWS/EC2", "CPUUtilization", "InstanceId", aws_instance.servidor.id, { stat = "Average", label = "CPU del servidor (%)", yAxis = "right" }],
          ]
        }
      },
      {
        type = "log", x = 0, y = 14, width = 24, height = 6
        properties = {
          title  = "Registros · últimas peticiones con error 5xx"
          region = local.region_actual
          view   = "table"
          query  = "SOURCE '${aws_cloudwatch_log_group.app.name}' | fields @timestamp, id_peticion, metodo, ruta, estado, error, donde, version | filter estado >= 500 | sort @timestamp desc | limit 20"
        }
      },
    ]
  })
}
