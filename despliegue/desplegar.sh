#!/usr/bin/env bash
# Corre DENTRO del servidor (lo envía GitHub Actions por SSM). No hace falta editarlo:
# lo propio de tu proyecto está en contenedor.conf, contenedor.env y comprobacion.sh.
#
#   desplegar.sh REGISTRO VERSION MODO REGION
#     MODO = completa    → comprobacion.sh (una operación real)    [por defecto]
#            solo-salud  → solo RUTA_SALUD responde 200             [para ver por qué NO basta]
#
# Estrategia: RECREAR con reversión automática. Para el contenedor actual, arranca el nuevo,
# lo comprueba y, si falla, vuelve a la ÚLTIMA VERSIÓN QUE PASÓ LA COMPROBACIÓN COMPLETA.
set -u
REGISTRO="$1"; VERSION="$2"; MODO="${3:-completa}"; REGION="$4"
AQUI="$(cd "$(dirname "$0")" && pwd)"
source "$AQUI/contenedor.conf"
ESTADO=/opt/despliegue            # aquí la instancia recuerda qué corre y qué fue verificado
mkdir -p "$ESTADO"

ACTIVA=$(cat "$ESTADO/version-activa" 2>/dev/null || echo "ninguna")
BUENA=$(cat "$ESTADO/version-verificada" 2>/dev/null || echo "")
registrar() { echo "$(date -u +%FT%TZ)  $1" >> "$ESTADO/historial.log"; }
# Al terminar, pase lo que pase: qué quedó corriendo y los últimos movimientos.
cierre() {
  rm -f "$ESTADO/secretos.env"
  echo "── Después"
  echo "  versión activa      $(cat "$ESTADO/version-activa" 2>/dev/null || echo ninguna)"
  # Sin la dirección del registro: trae el ID de la cuenta y este resumen se muestra en pantalla.
  echo "  contenedor          $( (docker inspect -f '{{.Config.Image}}  ({{.State.Status}})' "$NOMBRE" 2>/dev/null || echo ninguno) | sed 's#^[^/]*/##')"
  echo "── Historial (últimos 5)"
  tail -5 "$ESTADO/historial.log" 2>/dev/null | sed 's/^/  /'
}
trap cierre EXIT

echo "── Antes"
echo "  versión activa      $ACTIVA"
echo "  última verificada   ${BUENA:-ninguna}"
echo "  versión pedida      $VERSION   (comprobación: $MODO)"
echo "  registros           ${GRUPO_REGISTROS:-solo en el servidor}"

# 1) Preparar: bajar la imagen y leer los secretos. Si algo falla, no se toca nada de lo que corre.
echo "── 1. Preparar ${REGISTRO#*/}:$VERSION"   # sin la dirección del registro (trae el ID de la cuenta)
aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "${REGISTRO%%/*}" >/dev/null \
  || { echo "  ✘ no pude iniciar sesión en ECR"; echo "RESULTADO no se desplegó $VERSION: sin acceso a ECR (falla de acceso, no de versión)"; exit 2; }
docker pull -q "$REGISTRO:$VERSION" >/dev/null \
  || { echo "  ✘ la imagen no existe. NADA cambió: sigue $ACTIVA"; registrar "$VERSION  imagen-inexistente  sigue $ACTIVA"
       echo "RESULTADO no se desplegó $VERSION: la imagen no existe"; exit 2; }
echo "  ✔ imagen"

# Los secretos se escriben en un archivo que solo root puede leer y se borran al terminar.
SECRETOS_ENV="$ESTADO/secretos.env"
( umask 077; : > "$SECRETOS_ENV" )
for par in ${SECRETOS:-}; do
  var="${par%%=*}"; ruta="${par#*=}"
  if valor=$(aws ssm get-parameter --region "$REGION" --name "$ruta" --with-decryption \
               --query Parameter.Value --output text 2>/tmp/secreto.err); then
    echo "$var=$valor" >> "$SECRETOS_ENV"
    echo "  ✔ secreto $var ← $ruta"
  else
    echo "  ✘ secreto $var ← $ruta"
    sed 's/^/  │ /' /tmp/secreto.err
    echo "  NADA cambió: sigue $ACTIVA"
    registrar "$VERSION  sin-acceso-al-secreto $ruta  sigue $ACTIVA"
    echo "RESULTADO no se desplegó $VERSION: sin acceso a $ruta (falla de acceso, no de versión)"
    exit 3
  fi
done

arrancar() {  # $1 = versión
  docker rm -f "$NOMBRE" >/dev/null 2>&1
  local datos=(); [ -n "$RUTA_DATOS" ] && datos=(-v "$NOMBRE-datos:$RUTA_DATOS")
  # Registros: Docker manda a CloudWatch todo lo que la app imprime. Un flujo por arranque
  # (contenedor/versión/hora): cada despliegue o reinicio se ve como un flujo nuevo.
  # mode=non-blocking: si CloudWatch no responde, se pierden registros, pero la app NO se detiene.
  # docker logs sigue funcionando en el servidor (Docker guarda una copia local).
  local registros=()
  [ -n "${GRUPO_REGISTROS:-}" ] && registros=(--log-driver awslogs
    --log-opt awslogs-region="$REGION" --log-opt awslogs-group="$GRUPO_REGISTROS"
    --log-opt awslogs-stream="$NOMBRE/$1/$(date -u +%Y%m%dT%H%M%SZ)"
    --log-opt mode=non-blocking --log-opt max-buffer-size=4m)
  docker run -d --name "$NOMBRE" --restart unless-stopped -p 80:"$PUERTO_CONTENEDOR" \
    --env-file "$AQUI/contenedor.env" --env-file "$SECRETOS_ENV" "${datos[@]}" "${registros[@]}" \
    --label "version=$1" "$REGISTRO:$1" >/dev/null \
    || echo "  ✘ docker run falló (¿la máquina puede escribir en $GRUPO_REGISTROS?)"
}

comprobar() {  # $1 = modo. Devuelve 0 si la versión pasa.
  local i
  for i in $(seq 1 "$ESPERA_ARRANQUE"); do
    curl -fs "http://localhost$RUTA_SALUD" >/dev/null 2>&1 && break; sleep 1
  done
  local salud; salud=$(curl -s -o /dev/null -w '%{http_code}' "http://localhost$RUTA_SALUD")
  echo "  salud     GET $RUTA_SALUD → $salud  $(curl -s "http://localhost$RUTA_SALUD" | head -c 100)"
  [ "$salud" = "200" ] || return 1
  [ "$1" = "solo-salud" ] && { echo "  (modo solo-salud: no se probó ninguna operación real)"; return 0; }
  # La comprobación recibe los mismos secretos que el contenedor (por ejemplo, para borrar).
  ( while IFS='=' read -r k v; do export "$k=$v"; done < "$SECRETOS_ENV"
    bash "$AQUI/comprobacion.sh" "http://localhost" )
}

# 2) Cambiar y comprobar.
echo "── 2. Arrancar $VERSION y comprobar"
arrancar "$VERSION"
if comprobar "$MODO"; then
  echo "$VERSION" > "$ESTADO/version-activa"
  if [ "$MODO" = "completa" ]; then
    echo "$VERSION" > "$ESTADO/version-verificada"
    registrar "$VERSION  desplegada  verificada"
    echo "RESULTADO desplegada $VERSION (verificada con una operación real)"
  else
    registrar "$VERSION  desplegada  SIN verificar (solo-salud)"
    echo "RESULTADO desplegada $VERSION (solo salud: NO se verificó que funcione)"
  fi
  exit 0
fi

# 3) Falló: evidencia y reversión.
echo "── 3. $VERSION NO pasó la comprobación. Registros del contenedor:"
docker logs --tail 15 "$NOMBRE" 2>&1 | sed 's/^/  │ /'
if [ -z "$BUENA" ]; then
  registrar "$VERSION  falló  sin versión verificada a la cual volver"
  echo "RESULTADO falló $VERSION y no hay versión verificada a la cual volver"
  exit 1
fi
echo "── 4. Revertir a $BUENA (última versión verificada)"
arrancar "$BUENA"
if comprobar completa; then
  echo "$BUENA" > "$ESTADO/version-activa"
  registrar "$VERSION  falló  revertida a $BUENA"
  echo "RESULTADO falló $VERSION · revertida a $BUENA (comprobada de nuevo)"
else
  registrar "$VERSION  falló  la reversión a $BUENA TAMBIÉN falló"
  echo "RESULTADO falló $VERSION · la reversión a $BUENA TAMBIÉN falló: revisa datos y dependencias"
fi
exit 1
