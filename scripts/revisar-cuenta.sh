#!/usr/bin/env bash
# Revisión antes de trabajar o antes de una demostración. SOLO LEE: nada se crea.
# Hace de una vez las comprobaciones del paso 1 del README.
#   AWS_PROFILE=<tu perfil> bash scripts/revisar-cuenta.sh
set -u
cd "$(dirname "$0")/.."
R=$'\033[31m'; V=$'\033[32m'; A=$'\033[33m'; N=$'\033[0m'
fallos=0
ok()    { echo "  ${V}✔${N} $*"; }
aviso() { echo "  ${A}!${N} $*"; }
falla() { echo "  ${R}✘${N} $*"; fallos=$((fallos + 1)); }
valor() { sed -n "s/^$1 *= *\"\{0,1\}\([^\"]*\)\"\{0,1\}.*/\1/p" base/terraform.tfvars | head -1; }

PROYECTO=$(valor proyecto); REGION=$(valor region); REPO=$(valor repositorio_github)
ENTORNO=$(valor entorno); CREAR_OIDC=$(valor crear_proveedor_oidc)
ZONA="${REGION}a"; TIPO="t3.micro"

echo "== Herramientas"
if command -v terraform >/dev/null; then
  tv=$(terraform version -json 2>/dev/null | sed -n 's/.*"terraform_version": *"\([^"]*\)".*/\1/p')
  case "$tv" in 0.*|1.[0-9].*|1.10.*) falla "terraform $tv: se necesita 1.11 o más (bloqueo del estado en S3)";; *) ok "terraform $tv";; esac
else falla "falta terraform"; fi
command -v aws >/dev/null && ok "aws $(aws --version 2>&1 | cut -d' ' -f1 | cut -d/ -f2)" || { falla "falta la CLI de AWS"; exit 1; }
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then ok "gh con sesión iniciada"
else aviso "gh no está instalado o no tiene sesión: lo necesitas en el paso 4"; fi
command -v session-manager-plugin >/dev/null && ok "session-manager-plugin (entrar al servidor sin SSH)" \
  || aviso "falta session-manager-plugin: lo necesitas para entrar al servidor (RUNBOOK.md)"

echo "== Proyecto (base/terraform.tfvars)"
ok "proyecto=$PROYECTO · región=$REGION · entorno=$ENTORNO"
ok "repositorio de GitHub: $REPO"

echo "== Credenciales"
if [ -z "${AWS_PROFILE:-}" ]; then aviso "AWS_PROFILE vacío: se usan las credenciales por defecto"
elif ! aws configure list-profiles 2>/dev/null | grep -qx "$AWS_PROFILE"; then
  falla "el perfil '$AWS_PROFILE' no existe. Tienes: $(aws configure list-profiles | tr '\n' ' ')"; exit 1
fi
if id=$(aws sts get-caller-identity --query '[Account,Arn]' --output text 2>&1); then
  CUENTA=$(echo "$id" | cut -f1); ARN=$(echo "$id" | cut -f2); ok "cuenta $CUENTA · $ARN"
else
  echo "$id" | grep -qi sso && falla "la sesión SSO venció: aws sso login --profile ${AWS_PROFILE:-default}" \
                            || falla "credenciales inválidas: $(echo "$id" | tail -1)"
  echo; echo "${R}Sin credenciales no se puede seguir.${N}"; exit 1
fi
if [ -n "${AWS_PROFILE:-}" ] && aws configure get sso_session --profile "$AWS_PROFILE" >/dev/null 2>&1; then
  aviso "perfil SSO: la sesión dura pocas horas. Justo antes de una demostración: aws sso login --profile $AWS_PROFILE"
fi

echo "== Base del proyecto (paso 2)"
oidc=$(aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].Arn' --output text 2>/dev/null | tr '\t' '\n' | grep -c token.actions.githubusercontent.com)
propio=$(terraform -chdir=base state list 2>/dev/null | grep -c aws_iam_openid_connect_provider.github)
if [ "$oidc" = "1" ] && [ "$CREAR_OIDC" = "true" ] && [ "$propio" = "0" ]; then
  falla "la cuenta YA tiene el proveedor OIDC de GitHub: pon crear_proveedor_oidc = false"
elif [ "$oidc" = "0" ] && [ "$CREAR_OIDC" = "false" ]; then
  falla "la cuenta NO tiene proveedor OIDC de GitHub: pon crear_proveedor_oidc = true"
else ok "proveedor OIDC de GitHub: $([ "$CREAR_OIDC" = false ] && echo 'se reutiliza el de la cuenta' || echo 'lo crea la base')"; fi
BUCKET="$PROYECTO-tfstate-$CUENTA"
aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1 && ok "bucket del estado: $BUCKET" || aviso "aún no existe el bucket $BUCKET (paso 2)"
if aws ecr describe-repositories --region "$REGION" --repository-names "$PROYECTO" >/dev/null 2>&1; then
  ok "repositorio de imágenes: $(aws ecr list-images --region "$REGION" --repository-name "$PROYECTO" --query 'imageIds[].imageTag' --output text | tr '\t' ' ')"
else aviso "aún no existe el repositorio de imágenes $PROYECTO (paso 2)"; fi
[ -f infra/backend.hcl ] && ok "infra/backend.hcl generado" || aviso "falta infra/backend.hcl (paso 3)"
SECRETO="/$PROYECTO/$ENTORNO/token-admin"
if aws ssm describe-parameters --region "$REGION" --parameter-filters "Key=Name,Values=$SECRETO" --query 'Parameters[0].Type' --output text 2>/dev/null | grep -q SecureString; then
  ok "secreto $SECRETO (SecureString; el valor no se muestra)"
else aviso "aún no existe el secreto $SECRETO (paso 5)"; fi
# El tema de alertas: se muestra el nombre, no el ARN (trae el ID de la cuenta).
TEMA=$(aws sns list-topics --region "$REGION" --query "Topics[?ends_with(TopicArn, ':$PROYECTO-alertas')].TopicArn | [0]" --output text 2>/dev/null)
if [[ "$TEMA" == arn:* ]]; then
  conf=$(aws sns list-subscriptions-by-topic --region "$REGION" --topic-arn "$TEMA" --query "length(Subscriptions[?SubscriptionArn!='PendingConfirmation'])" --output text 2>/dev/null)
  pend=$(aws sns list-subscriptions-by-topic --region "$REGION" --topic-arn "$TEMA" --query "length(Subscriptions[?SubscriptionArn=='PendingConfirmation'])" --output text 2>/dev/null)
  if [ "${conf:-0}" -ge 1 ] 2>/dev/null; then ok "tema de alertas $PROYECTO-alertas: $conf suscripción(es) confirmada(s)"
  else aviso "el tema $PROYECTO-alertas no tiene suscripciones confirmadas: las alarmas sonarán sin avisarle a nadie (paso 5)"; fi
  [ "${pend:-0}" -ge 1 ] 2>/dev/null && aviso "$pend suscripción(es) sin confirmar: abre el correo de AWS Notifications y confirma"
else aviso "aún no existe el tema de alertas $PROYECTO-alertas (paso 2)"; fi
if command -v gh >/dev/null; then
  real=$(gh api "repos/$REPO/actions/oidc/customization/sub" --jq .sub_claim_prefix 2>/dev/null)
  if [ -z "$real" ]; then aviso "no pude consultar cómo se presenta $REPO ante AWS (¿existe el repo?)"
  elif [ "$real" = "$(valor sujeto_github)" ]; then ok "sujeto_github coincide con lo que firma GitHub"
  else falla "sujeto_github no coincide. GitHub firma como: $real"; fi
  vars=$(gh variable list --repo "$REPO" --json name --jq '.[].name' 2>/dev/null | tr '\n' ' ')
  case "$vars" in *AWS_ROLE_ARN*) ok "variables de GitHub: $vars";; *) aviso "faltan las variables en GitHub (paso 4)";; esac
fi

echo "== Red e imagen del sistema operativo en $REGION"
vpc=$(aws ec2 describe-vpcs --region "$REGION" --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text 2>&1)
[[ "$vpc" == vpc-* ]] && ok "red por defecto $vpc" || falla "no hay red (VPC) por defecto en $REGION"
sub=$(aws ec2 describe-subnets --region "$REGION" --filters Name=vpc-id,Values="$vpc" Name=availability-zone,Values="$ZONA" --query 'Subnets[0].SubnetId' --output text 2>&1)
[[ "$sub" == subnet-* ]] && ok "subred en $ZONA" || falla "no hay subred por defecto en $ZONA"
zonas=$(aws ec2 describe-subnets --region "$REGION" --filters Name=vpc-id,Values="$vpc" Name=default-for-az,Values=true --query 'length(Subnets)' --output text 2>&1)
[ "${zonas:-0}" -ge 2 ] 2>/dev/null && ok "$zonas subredes por defecto (el balanceador pide al menos 2 zonas)" \
  || falla "el balanceador necesita subredes por defecto en al menos 2 zonas (hay ${zonas:-0})"
ofer=$(aws ec2 describe-instance-type-offerings --region "$REGION" --location-type availability-zone --filters Name=location,Values="$ZONA" Name=instance-type,Values="$TIPO" --query 'length(InstanceTypeOfferings)' --output text 2>&1)
[ "$ofer" = "1" ] && ok "$TIPO disponible en $ZONA" || falla "$TIPO no existe en $ZONA: cambia 'zona' en el módulo"
ami=$(aws ssm get-parameter --region "$REGION" --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query Parameter.Value --output text 2>&1)
[[ "$ami" == ami-* ]] && ok "Amazon Linux 2023 $ami" || falla "no encontré la imagen de Amazon Linux 2023"

echo "== Permisos (ensayo sin crear nada y simulador de IAM)"
if [[ "$vpc" == vpc-* && "$sub" == subnet-* && "$ami" == ami-* ]]; then
  s=$(aws ec2 run-instances --region "$REGION" --dry-run --image-id "$ami" --instance-type "$TIPO" --subnet-id "$sub" 2>&1)
  echo "$s" | grep -q DryRunOperation && ok "lanzar instancias" || falla "lanzar instancias: $(echo "$s" | tail -1 | cut -c1-120)"
fi
fuente="$ARN"
[[ "$ARN" == *":assumed-role/"* ]] && fuente=$(aws iam get-role --role-name "$(echo "$ARN" | cut -d/ -f2)" --query Role.Arn --output text 2>/dev/null || echo "")
acciones="ec2:TerminateInstances ec2:CreateSecurityGroup ec2:DeleteSecurityGroup iam:CreateRole iam:PassRole iam:CreateInstanceProfile iam:PutRolePolicy s3:CreateBucket s3:PutBucketPolicy ecr:CreateRepository elasticloadbalancing:CreateLoadBalancer elasticloadbalancing:CreateTargetGroup ssm:PutParameter ssm:StartSession logs:CreateLogGroup logs:FilterLogEvents cloudwatch:PutMetricAlarm cloudwatch:PutDashboard sns:CreateTopic sns:Subscribe"
if [ -n "$fuente" ] && sim=$(aws iam simulate-principal-policy --policy-source-arn "$fuente" --action-names $acciones \
     --query 'EvaluationResults[?EvalDecision!=`allowed`].EvalActionName' --output text 2>/dev/null); then
  [ -z "$sim" ] && ok "EC2, IAM, S3, ECR, balanceadores, Parameter Store, CloudWatch y SNS" || falla "te faltan permisos: $sim"
else aviso "no pude usar el simulador de IAM; si tu rol es de administrador no hay problema"; fi

echo "== Lo que ya está encendido"
vivas=$(aws ec2 describe-instances --region "$REGION" --filters "Name=tag:Proyecto,Values=$PROYECTO" Name=instance-state-name,Values=pending,running,stopped --query 'Reservations[].Instances[].InstanceId' --output text 2>/dev/null)
[ -n "$vivas" ] && aviso "servidor encendido: $vivas (cobra por hora; destrúyelo al terminar, paso 12)" || ok "ningún servidor del proyecto encendido"
albs=$(aws elbv2 describe-load-balancers --region "$REGION" --query "LoadBalancers[?starts_with(LoadBalancerName, '${PROYECTO:0:20}')].LoadBalancerName" --output text 2>/dev/null)
[ -n "$albs" ] && aviso "balanceador encendido: $albs (cobra por hora; destrúyelo al terminar, paso 12)" || ok "ningún balanceador del proyecto encendido"

echo
if [ "$fallos" -eq 0 ]; then echo "${V}Listo: cuenta $CUENTA, región $REGION.${N}"
else echo "${R}$fallos problema(s). Arréglalos antes de seguir.${N}"; exit 1; fi
