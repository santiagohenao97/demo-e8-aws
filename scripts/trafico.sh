#!/usr/bin/env bash
# Simula usuarios del servicio: cada segundo alguien mira la lista e intenta reservar.
# Sin tráfico no hay señales: las métricas y los registros necesitan peticiones.
#
#   bash scripts/trafico.sh http://<url-del-balanceador>      (Ctrl+C para detenerlo)
#   bash scripts/trafico.sh http://localhost:8080             (en local, con Docker)
#
# Usa solo las canchas 1 y 2: la cancha 3 a las 21:00 la usa la comprobación del despliegue
# (despliegue/comprobacion.sh) y no debe estar ocupada.
# Uno de cada diez usuarios se equivoca de hora (07:00): esos reciben 400, un error DEL USUARIO.
set -u
URL="${1:?Uso: bash scripts/trafico.sh http://<url-del-balanceador>}"
NOMBRES=(Camila Andrés Valentina Mateo Sofía Julián Daniela Tomás Laura Felipe)
HORAS=(08 09 10 11 12 13 14 15 16 17 18 19 20 21)

echo "Tráfico hacia $URL (Ctrl+C para detener)"
echo "hora UTC  petición                respuesta"
while true; do
  curl -s -o /dev/null -m 5 "$URL/reservas"
  cancha=$((RANDOM % 2 + 1))
  hora=${HORAS[$((RANDOM % ${#HORAS[@]}))]}
  [ $((RANDOM % 10)) -eq 0 ] && hora=07
  nombre=${NOMBRES[$((RANDOM % ${#NOMBRES[@]}))]}
  codigo=$(curl -s -o /dev/null -m 5 -w '%{http_code}' -X POST "$URL/reservas" \
    -H 'Content-Type: application/json' \
    -d "{\"cancha\": $cancha, \"hora\": \"$hora:00\", \"nombre\": \"$nombre\"}")
  case "$codigo" in
    201) nota="reservada" ;;
    409) nota="ocupada (4xx: normal)" ;;
    400) nota="dato inválido (4xx: del usuario)" ;;
    5*)  nota="ERROR DEL SERVICIO" ;;
    000) nota="sin respuesta" ;;
    *)   nota="" ;;
  esac
  printf '%s  POST cancha=%s %s:00    %s %s   (%s)\n' "$(date -u +%H:%M:%S)" "$cancha" "$hora" "$codigo" "$nota" "$nombre"
  sleep 0.5
done
