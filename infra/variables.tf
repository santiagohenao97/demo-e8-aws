# proyecto, region, entorno y repositorio llegan en base.auto.tfvars, que se genera desde base/.
# tipo_instancia está en terraform.tfvars. acceso_cidr se pasa en el comando (-var).

variable "proyecto" {
  description = "Nombre corto del proyecto (de base/)."
  type        = string
}

variable "region" {
  description = "Región de AWS (de base/)."
  type        = string
}

variable "entorno" {
  description = "Entorno (de base/)."
  type        = string
}

variable "repositorio" {
  description = "Repositorio de GitHub dueño/nombre (de base/): ahí vive el RUNBOOK.md que citan las alarmas."
  type        = string
}

variable "tipo_instancia" {
  description = "Tamaño de la instancia."
  type        = string
}

variable "acceso_cidr" {
  description = "Desde dónde se entra al balanceador. Tu IP con /32: -var \"acceso_cidr=$(curl -s https://checkip.amazonaws.com)/32\""
  type        = string

  validation {
    condition     = can(cidrhost(var.acceso_cidr, 0)) && var.acceso_cidr != "0.0.0.0/0"
    error_message = "Indica un CIDR válido y distinto de 0.0.0.0/0: el servicio no se abre a todo internet."
  }
}

variable "abrir_al_publico" {
  description = "Encuentro 10: abre el balanceador a todo internet mientras dura la clase. Por defecto, cerrado."
  type        = bool
  default     = false
}
