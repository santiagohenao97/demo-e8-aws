# Runbook · reservas-canchas-e8

Para quien recibe el aviso de una alarma. **No hace falta conocer el código.** Sigue los pasos en orden, anota lo que ves en cada uno y no cambies nada antes del paso 6.

| Dato | Valor |
|---|---|
| Servicio | `reservas-canchas-e8` · entorno `demostracion` · región `us-east-2` |
| Registros | CloudWatch Logs, grupo `/reservas-canchas-e8/demostracion/app` (7 días) |
| Alarmas | `reservas-canchas-e8-demostracion-errores-5xx` · `reservas-canchas-e8-demostracion-sin-servidor-sano` |
| Desplegar o revertir | `gh workflow run desplegar.yml -f version=<versión>` |
| Horas | Todo en **UTC**. Colombia = UTC − 5 (las 20:14 UTC son las 15:14 en Colombia) |

**Antes de empezar**, en una terminal y desde la carpeta del repositorio:

```bash
export AWS_PROFILE=<tu-perfil>
aws sts get-caller-identity          # debe responder con tu usuario. Si falla, no sigas: no verás nada
```

En Git Bash (Windows), antepón `MSYS_NO_PATHCONV=1` a los comandos que llevan `/reservas-canchas-e8/…`; si no, Git Bash cambia esa ruta por una carpeta de Windows.

---

## Alarma: errores-5xx

**Qué significa:** la app respondió **3 o más errores 5xx por minuto, dos minutos seguidos**. Un 5xx es una falla del servicio. Los 4xx (dato inválido, cancha ocupada, borrar sin token) son del usuario y no cuentan.
**A quién afecta:** a los usuarios cuyas peticiones fallan. Pueden ser todos o solo algunos: el paso 3 lo dice.

### 1. Comprobación inicial: ¿sigue pasando?

```bash
aws cloudwatch describe-alarms --region us-east-2 \
  --alarm-names reservas-canchas-e8-demostracion-errores-5xx \
  --query 'MetricAlarms[].[StateValue,StateUpdatedTimestamp,StateReason]' --output text
```

Esperado: `ALARM`, la hora en que cambió y los errores de los últimos minutos, por ejemplo `[6.0 (03/12/26 20:31:00), 5.0 (03/12/26 20:30:00)]`.

- Si dice `OK`, ya no está pasando. Sigue igual hasta el paso 4: hay que saber qué pasó.
- **Anota:** la hora de inicio (la de los valores más antiguos) y cuántos errores por minuto.

### 2. ¿El servicio está vivo?

```bash
curl -s -m 5 "$(terraform -chdir=infra output -raw url)/salud"
```

- `{"estado": "ok", "version": "…"}` → está vivo: fallan **algunas** peticiones, no todas. **Anota la versión.**
- Un timeout, un `502` o un `503` → no es esta alarma: ve a [sin-servidor-sano](#alarma-sin-servidor-sano).

⚠ Que `/salud` responda no significa que los usuarios estén bien. Solo dice que el proceso contesta.

### 3. ¿Qué peticiones fallan?

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --since 15m \
  --format short --filter-pattern '{ $.estado >= 500 }'
```

Mira en cada línea: `metodo`, `ruta`, `cancha`, `hora`, `error`, `donde` y `version`.

- **Anota qué tienen en común** las que fallan (¿la misma ruta?, ¿la misma hora pedida?, ¿el mismo error?) y qué **no** tienen en común.
- Si no sale nada, los 5xx no los respondió la app. Repite el paso 2.

### 4. ¿Qué cambió, y cuándo?

```bash
gh run list --workflow desplegar.yml --limit 3
```

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --since 3h \
  --format short --filter-pattern '{ $.evento = "arranque" }'
```

El primero dice qué versión se desplegó y cuándo. El segundo, cuándo arrancó cada versión: un arranque **sin** despliegue es un reinicio.

Compara con la hora de inicio del paso 1.

⚠ **Que coincidan en el tiempo no prueba que el cambio sea la causa.** Busca evidencia que los una:

- ¿El `donde` del paso 3 apunta a algo que cambió en esa versión?
- ¿Había errores iguales **antes** del cambio? Cambia `<versión>` por la que anotaste en el paso 2:

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --since 3h \
  --format short --filter-pattern '{ ($.estado >= 500) && ($.version != "<versión>") }'
```

Si sale vacío, antes de esa versión no había errores 5xx.

### 5. Sigue una petición que falló

Copia un `id_peticion` del paso 3 y busca todo lo que dejó:

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --since 1h \
  --format short --filter-pattern '{ $.id_peticion = "<id>" }'
```

Si un usuario reporta la falla, el id viene en su respuesta (`"id_peticion"`) y en la cabecera `X-Id-Peticion`. Con ese id se pasa de miles de líneas a las de su petición.

### 6. Decide: primero mitigar, después entender

| Lo que encontraste | Qué haces |
|---|---|
| Los errores empezaron con un despliegue, antes no había, y `donde` apunta a código de esa versión | **Revertir**: desplegar la versión anterior (abajo) |
| Los errores no coinciden con un despliegue (`database is locked`, `readonly database`, disco lleno…) | **No revertas**: el código no cambió. Escala con lo que anotaste |
| No estás seguro | **Escala**. No adivines |

La versión anterior es la penúltima de `gh run list` que terminó bien (✓):

```bash
gh workflow run desplegar.yml -f version=<versión-anterior>
```

Revertir quita el síntoma. **No** arregla la causa: eso es el paso 8.

### 7. Verifica

Repite la petición que fallaba. Cambia `<hora>` por una de las que anotaste en el paso 3 (por ejemplo `08:00`):

```bash
curl -s -m 5 -o /dev/null -w '%{http_code}\n' -X POST "$(terraform -chdir=infra output -raw url)/reservas" \
  -H 'Content-Type: application/json' -d '{"cancha": 2, "hora": "<hora>", "nombre": "runbook"}'
```

`201` (o `409` si ya estaba ocupada) → ya no falla. `500` → no se arregló: vuelve al paso 3.

En 2 o 3 minutos, repite el paso 1: debe decir `OK`. También llega un aviso de `OK`.

### 8. Registra

Copia esto en el incidente y llénalo:

```
Inicio (UTC):       hora del primer error (paso 1)
Detección (UTC):    hora del aviso
Mitigación (UTC):   hora en que la alarma volvió a OK (paso 7)
Síntoma:            qué veían los usuarios
Evidencia:          qué registros y qué métricas lo muestran
Hipótesis:          qué creíste que pasaba, y por qué
Decisión:           qué hiciste (revertir, escalar) y su resultado
Causa:              si ya se sabe; si no, "pendiente"
Siguiente paso:     lo que evita que se repita (por ejemplo, la prueba que faltaba)
Este runbook:       el paso donde te trabaste y qué le falta
```

---

## Alarma: sin-servidor-sano

**Qué significa:** el balanceador no tiene ningún servidor que responda `/salud`. **Nadie** puede usar el servicio.

⚠ Recién creado el servicio, antes del primer despliegue, esta alarma suena: es correcto, todavía no corre ninguna versión.

### 1. Comprobación inicial

```bash
aws cloudwatch describe-alarms --region us-east-2 \
  --alarm-names reservas-canchas-e8-demostracion-sin-servidor-sano \
  --query 'MetricAlarms[].[StateValue,StateUpdatedTimestamp,StateReason]' --output text
```

```bash
curl -s -m 5 -o /dev/null -w '%{http_code}\n' "$(terraform -chdir=infra output -raw url)/salud"
```

`502` o `503` confirman: el balanceador responde, pero no tiene a quién pasarle la petición. Un timeout: revisa primero que tu IP no haya cambiado (paso 6 del README).

### 2. ¿Por qué el balanceador no lo ve sano?

```bash
aws elbv2 describe-target-health --region us-east-2 \
  --target-group-arn "$(aws elbv2 describe-target-groups --region us-east-2 --names "$(terraform -chdir=infra output -raw grupo_destino)" --query 'TargetGroups[0].TargetGroupArn' --output text)" \
  --query 'TargetHealthDescriptions[].TargetHealth' --output table
```

| `Reason` | Qué quiere decir |
|---|---|
| `Target.FailedHealthChecks` / `Target.Timeout` | El servidor no contesta `/salud`: el contenedor no corre o no responde |
| `Target.ResponseCodeMismatch` | Contesta, pero no con `200` |
| `Elb.InitialHealthChecking` | Recién registrado: espera 20 segundos |

### 3. Mira dentro del servidor (sin SSH)

```bash
aws ssm start-session --region us-east-2 --target "$(terraform -chdir=infra output -raw id_instancia)"
```

Ya dentro:

```bash
sudo docker ps -a --format '{{.Names}}  {{.Image}}  {{.Status}}'
sudo docker logs --tail 20 reservas
tail -5 /opt/despliegue/historial.log
exit
```

### 4. Decide

| Lo que encontraste | Qué haces |
|---|---|
| El contenedor está detenido (`Exited`) | Desplegar otra vez la versión activa (`tail` del historial): `gh workflow run desplegar.yml -f version=<activa>` |
| No hay contenedor y el historial está vacío | Nunca se desplegó: despliega una versión |
| La sesión no abre o SSM no ve el servidor | Escala: el servidor no responde |

### 5. Verifica y registra

`/salud` → `200`, y en 2 o 3 minutos la alarma en `OK`. Registra como en el paso 8 de la otra alarma.

---

## Lo que este runbook no ve

- **Dentro de SQLite y del volumen**: bloqueos, espacio, archivos dañados. Solo se ven como errores en los registros.
- **Memoria y disco del servidor**: CloudWatch no los mide sin instalar un agente.
- **Peticiones que no llegaron al balanceador** (un nombre mal escrito, una IP sin permiso): para el servicio no existieron.
- **Registros perdidos**: si CloudWatch no responde, Docker descarta registros para no detener la app (`mode=non-blocking`). La falta de un registro no prueba que algo no pasó.
- **Trazas**: hay un solo servicio. El `id_peticion` permite seguir una petición, pero nada mide cuánto tarda cada paso dentro de la app.
