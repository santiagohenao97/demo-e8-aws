variable "nombre" {
  description = "Nombre base del servicio."
  type        = string
}

variable "entorno" {
  description = "Entorno (demostracion, pruebas...)."
  type        = string
}

variable "zona" {
  description = "Letra de la zona de disponibilidad. Si el tipo de instancia no existe allí, cambia la letra."
  type        = string
  default     = "a"
}

variable "tipo_instancia" {
  description = "Tamaño de la instancia. Limitado a tamaños pequeños para no generar costos por error."
  type        = string

  validation {
    condition     = contains(["t3.micro", "t3.small"], var.tipo_instancia)
    error_message = "Usa t3.micro o t3.small."
  }
}

variable "acceso_cidr" {
  description = "Desde dónde se puede entrar al balanceador, por ejemplo tu IP con /32."
  type        = string

  validation {
    condition     = can(cidrhost(var.acceso_cidr, 0)) && var.acceso_cidr != "0.0.0.0/0"
    error_message = "Indica un CIDR válido y distinto de 0.0.0.0/0: el servicio no se abre a todo internet."
  }
}

variable "abrir_al_publico" {
  description = "Si es true, se agrega una regla que deja entrar a todo internet por el puerto 80. Por defecto, no existe."
  type        = bool
  default     = false
}

variable "ecr_repositorio_arn" {
  description = "Repositorio del que la instancia puede bajar imágenes (y ningún otro)."
  type        = string
}

variable "ruta_salud" {
  description = "Ruta que el balanceador consulta para saber si el servidor está vivo."
  type        = string
  default     = "/salud"
}

variable "tema_alertas_arn" {
  description = "Tema de SNS al que publican las alarmas (lo crea base/)."
  type        = string
}

variable "enlace_runbook" {
  description = "Dirección del runbook. Va en la descripción de cada alarma: quien recibe el aviso sabe qué hacer."
  type        = string
}

variable "umbral_errores" {
  description = "Errores 5xx por minuto que cuentan como un minuto malo. La alarma pide dos minutos malos seguidos."
  type        = number
  default     = 3
}

variable "dias_registros" {
  description = "Días que CloudWatch guarda los registros. Más días = más costo."
  type        = number
  default     = 7
}
