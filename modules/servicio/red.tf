# ─── RED: QUIÉN PUEDE HABLAR CON QUIÉN ───
# Cada regla es un flujo de la tabla del README. Si un flujo no está aquí, está DENEGADO:
# un grupo de seguridad niega todo lo que no permite, y lo hace en silencio (timeout).
#
#   Flujo 1  tu IP        → balanceador   TCP 80   lo necesita el usuario
#   Flujo 2  balanceador  → servidor      TCP 80   lo necesita el usuario
#   Flujo 3  servidor     → AWS (ECR, SSM, Parameter Store, CloudWatch Logs)   TCP 443   lo necesita la operación
#
# Las dos exposiciones que el Encuentro 7 encontró y cerró (la puerta lateral y los permisos
# amplios) ya no existen en esta plantilla.

data "aws_region" "actual" {}

data "aws_vpc" "por_defecto" {
  default = true
}

# El balanceador pide al menos dos zonas: usa todas las subredes por defecto de la red.
data "aws_subnets" "todas" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.por_defecto.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# El servidor vive en una sola zona.
data "aws_subnets" "zona" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.por_defecto.id]
  }
  filter {
    name   = "availability-zone"
    values = ["${data.aws_region.actual.region}${var.zona}"]
  }
}

# ═══ Grupo de seguridad del BALANCEADOR: la única puerta de entrada ═══
resource "aws_security_group" "balanceador" {
  name_prefix = "${var.nombre}-balanceador-"
  description = "Entrada al servicio ${var.nombre}"
  vpc_id      = data.aws_vpc.por_defecto.id

  tags = {
    Name = "${var.nombre}-${var.entorno}-balanceador"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "usuario_a_balanceador" {
  security_group_id = aws_security_group.balanceador.id
  description       = "Flujo 1: HTTP desde el origen permitido"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = var.acceso_cidr
}

# Encuentro 10: la puerta abierta a todo internet. Solo existe si se pide (-var abrir_al_publico=true)
# y se quita igual (-var abrir_al_publico=false): el plan muestra "1 to add" y "1 to destroy".
# No se hace relajando acceso_cidr: la regla de arriba sigue prohibiendo 0.0.0.0/0 por descuido.
resource "aws_vpc_security_group_ingress_rule" "publico_a_balanceador" {
  count             = var.abrir_al_publico ? 1 : 0
  security_group_id = aws_security_group.balanceador.id
  description       = "Encuentro 10: HTTP desde todo internet, solo durante la clase"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "balanceador_a_servidor" {
  security_group_id            = aws_security_group.balanceador.id
  description                  = "Flujo 2: el balanceador solo habla con el servidor"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.servidor.id
}

# ═══ Grupo de seguridad del SERVIDOR: solo acepta al balanceador ═══
resource "aws_security_group" "servidor" {
  name_prefix = "${var.nombre}-servidor-"
  description = "Servidor del servicio ${var.nombre}"
  vpc_id      = data.aws_vpc.por_defecto.id

  tags = {
    Name = "${var.nombre}-${var.entorno}-servidor"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# El origen no es una IP: es "cualquiera que tenga el grupo del balanceador".
resource "aws_vpc_security_group_ingress_rule" "balanceador_a_servidor" {
  security_group_id            = aws_security_group.servidor.id
  description                  = "Flujo 2: HTTP solo desde el balanceador"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.balanceador.id
}

# Salida solo por HTTPS: ECR, SSM, Parameter Store, CloudWatch Logs y los paquetes del sistema van por 443.
# Los registros de la app salen por aquí: sin esta regla, no llegan a CloudWatch.
# El DNS de la red (169.254.169.253) y los metadatos de la instancia no pasan por esta regla.
resource "aws_vpc_security_group_egress_rule" "servidor_a_aws" {
  security_group_id = aws_security_group.servidor.id
  description       = "Flujo 3: salida HTTPS hacia AWS y los paquetes del sistema"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}
