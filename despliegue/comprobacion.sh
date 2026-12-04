#!/usr/bin/env bash
# ─── LA COMPROBACIÓN DE TU VERSIÓN ─── (reescríbela para tu proyecto)
#
# Debe hacer lo que hace un usuario de verdad y salir con 0 solo si funcionó.
# Aquí: crear una reserva, verla en la lista y borrarla.
# Responde a UNA pregunta: "¿esta versión hace su trabajo?". No a "¿el proceso está vivo?".
#
# Uso: comprobacion.sh URL      (el despliegue la llama con http://localhost)
# Recibe los secretos de contenedor.conf como variables de entorno (aquí, TOKEN_ADMIN).
# Cada petición lleva su propio identificador (X-Id-Peticion): en los registros se distinguen
# las peticiones de la comprobación de las de los usuarios.
set -u
URL="${1:?Falta la URL}"
ENTRADA='{"cancha": 3, "hora": "21:00", "nombre": "comprobacion-despliegue"}'
ID="comprobacion-$(date -u +%H%M%S)"

CODIGO=$(curl -s -o /tmp/comprobacion.out -w '%{http_code}' -X POST "$URL/reservas" \
  -H "X-Id-Peticion: $ID-crear" -H 'Content-Type: application/json' -d "$ENTRADA")
echo "  entrada   POST /reservas cancha=3 hora=21:00"
echo "  esperado  201"
echo "  obtenido  $CODIGO  $(head -c 120 /tmp/comprobacion.out)"
[ "$CODIGO" = "201" ] || exit 1

NUM=$(sed -n 's/.*"id": *\([0-9]*\).*/\1/p' /tmp/comprobacion.out)
curl -s -H "X-Id-Peticion: $ID-listar" "$URL/reservas" | grep -q '"nombre": "comprobacion-despliegue"' \
  || { echo "  la reserva no aparece en GET /reservas"; exit 1; }
CODIGO=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$URL/reservas/$NUM" \
  -H "X-Id-Peticion: $ID-borrar" -H "Authorization: Bearer ${TOKEN_ADMIN:-}")
[ "$CODIGO" = "200" ] || { echo "  borrar con el token dio $CODIGO, se esperaba 200"; exit 1; }
echo "  la reserva se creó, se listó y se borró (con el token)"
