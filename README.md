# Plantilla · telemetría, alertas y respuesta a incidentes en AWS

El servicio del Encuentro 7, ya con sus puertas cerradas, ahora **deja señales**: un registro por petición con su identificador, las métricas del balanceador, dos alarmas que avisan por correo y un **runbook** que otra persona puede seguir. Incluye una **falla controlada** para probarlo todo.

```
 tu IP ──► balanceador (ALB) ──► servidor EC2 ──► contenedor :8000 ──► volumen /data
              │  pone un id a cada petición          │  una línea JSON por petición
              │  (X-Amzn-Trace-Id)                   │  (con ese id, su estado y su duración)
              ▼                                      ▼
        MÉTRICAS cada minuto                   REGISTROS en CloudWatch Logs
        peticiones · 5xx · latencia · sanos    /reservas-canchas-e8/demostracion/app
              │
              ▼
        ALARMAS ──► tema SNS ──► tu correo ──► RUNBOOK.md
        errores-5xx · sin-servidor-sano
```

La app es **reservas-canchas** (la misma del curso). Trae tres versiones nuevas:

| Etiqueta | Qué es | Qué se ve en las señales |
|---|---|---|
| `v1.7.0` | Registros estructurados: una línea JSON por petición, con `id_peticion`, `estado`, `duracion_ms` y `version` | Cada petición se puede buscar y seguir |
| `v1.7.1` | La respuesta de una reserva incluye la **tarifa** (diurna o nocturna) | La comprobación del despliegue pasa… y aun así algunas reservas fallan. **La falla controlada** |
| `v1.7.2` | Corrige la tarifa y agrega **la prueba que faltaba** | La alarma no vuelve a sonar por esto |

## Qué hay en cada carpeta

```
demo-e8-aws/
├── app/  tests/  Dockerfile    ← TU aplicación (app/main.py: registrar() e id_de_peticion(); app/consola.html: la consola de fallas)
├── base/                       ← UNA vez por proyecto: estado, repositorio ECR, rol de GitHub y TEMA DE ALERTAS
├── infra/                      ← el servicio. Su estado vive en S3
├── modules/servicio/
│   ├── red.tf  balanceador.tf  identidad.tf  servidor.tf   ← los del Encuentro 7, sin las exposiciones
│   └── telemetria.tf           ← NUEVO: grupo de registros, dos alarmas y un panel
├── despliegue/
│   ├── contenedor.conf         ← NUEVO: GRUPO_REGISTROS, a dónde manda Docker lo que la app imprime
│   └── …                       ← desplegar.sh, comprobacion.sh, contenedor.env (como en el Encuentro 7)
├── RUNBOOK.md                  ← NUEVO: qué hacer cuando suena cada alarma
├── ejemplos/registros.jsonl    ← NUEVO: registros ficticios para practicar sin nube
└── scripts/
    ├── revisar-cuenta.sh       ← revisa todo antes de empezar. Solo lee
    └── trafico.sh              ← NUEVO: simula usuarios (sin tráfico no hay señales)
```

## Las señales del servicio

| Señal | De dónde sale | Responde | Dónde se ve |
|---|---|---|---|
| **Registros** | La app imprime una línea JSON por petición; Docker la manda a CloudWatch Logs | ¿Qué le pasó a **esta** petición? | `aws logs tail` |
| **Métricas** | El balanceador las publica solo, cada minuto, sin instrumentar nada | ¿Cuántas peticiones, cuántos errores, qué tan rápido, cuántos sanos? | Las alarmas y el panel |
| **Alarmas** | Una regla sobre una métrica, con umbral y duración | ¿Alguien tiene que actuar **ahora**? | Tu correo y `describe-alarms` |
| **Runbook** | `RUNBOOK.md` | ¿Qué hago cuando llega el aviso? | El enlace viene en cada alarma |

Una línea de registro de `v1.7.0`:

```json
{"momento": "2026-12-03T20:31:07.412Z", "nivel": "info", "evento": "peticion", "id_peticion": "1-6750a1b2-0a1b2c3d4e5f60718293a4b5", "metodo": "POST", "ruta": "/reservas", "estado": 201, "duracion_ms": 4.1, "cancha": 2, "hora": "18:00", "version": "1.7.0"}
```

`momento` está en UTC (la `Z`). `id_peticion` es el identificador que el balanceador pone a cada petición: la app lo copia en el registro y lo devuelve en la cabecera `X-Id-Peticion`. **Nunca** se registran el token, la cabecera `Authorization` ni el nombre de quien reserva.

---

## 0. Antes de empezar

Lo mismo del Encuentro 7: Terraform 1.11 o más, la CLI de AWS, `gh` con sesión iniciada y el [plugin de Session Manager](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html). Además, un correo donde recibir las alertas.

**En cada terminal nueva**:

```bash
export AWS_PROFILE=<tu-perfil>
aws sts get-caller-identity
```

En **Git Bash** (Windows), antepón `MSYS_NO_PATHCONV=1` a los comandos que llevan una ruta como `/reservas-canchas-e8/…`: si no, Git Bash la cambia por una carpeta de Windows.

## 1. Revisar la cuenta (no crea nada)

```bash
bash scripts/revisar-cuenta.sh
```

Además de lo del Encuentro 7, revisa que exista el tema de alertas y que tenga **al menos una suscripción confirmada**.

## 2. Crear la base (una vez)

Edita `base/terraform.tfvars` (proyecto, región, repositorio, `sujeto_github`, entorno, `crear_proveedor_oidc`) y:

```bash
terraform -chdir=base init
terraform -chdir=base plan        # Plan: 12 to add (los 11 del Encuentro 7 + el tema de alertas)
terraform -chdir=base apply
```

Esta plantilla usa `proyecto = "reservas-canchas-e8"`. El tema de alertas vive en la base porque se queda entre clases: tu suscripción se confirma **una sola vez**.

## 3. Conectar `infra/` con la base

```bash
terraform -chdir=base output -raw backend_hcl > infra/backend.hcl
terraform -chdir=base output -raw base_tfvars > infra/base.auto.tfvars
terraform -chdir=infra init -backend-config=backend.hcl
```

`base.auto.tfvars` ahora también trae `repositorio`: las alarmas lo usan para enlazar `RUNBOOK.md`.

## 4. Conectar GitHub (una vez)

```bash
REPO=<tu-usuario>/<tu-repo>
gh api -X PUT repos/$REPO/environments/demostracion
gh variable set AWS_ROLE_ARN    --repo $REPO --body "$(terraform -chdir=base output -raw rol_github)"
gh variable set ECR_REPOSITORIO --repo $REPO --body "$(terraform -chdir=base output -raw ecr_repositorio)"
gh variable set AWS_REGION      --repo $REPO --body us-east-2
gh variable set PROYECTO        --repo $REPO --body reservas-canchas-e8
gh variable set ENTORNO         --repo $REPO --body demostracion
```

## 5. El secreto y quién recibe las alertas (una vez)

El token para borrar, como en el Encuentro 7:

```bash
aws ssm put-parameter --region us-east-2 --type SecureString \
  --name /reservas-canchas-e8/demostracion/token-admin \
  --value "$(openssl rand -hex 16)"
```

Tu correo, suscrito al tema de alertas. **No** va en ningún archivo del repositorio (es público): se suscribe una vez con la CLI y Terraform no lo administra.

```bash
aws sns subscribe --region us-east-2 --protocol email \
  --topic-arn "$(terraform -chdir=base output -raw tema_alertas)" \
  --notification-endpoint <tu-correo>
```

Llega un correo de **AWS Notifications**: abre el enlace **Confirm subscription**. Mientras no lo confirmes, las alarmas suenan sin avisarle a nadie (`revisar-cuenta.sh` lo detecta).

## 6. Crear el servicio

```bash
terraform -chdir=infra apply -var "acceso_cidr=$(curl -s https://checkip.amazonaws.com)/32"
```

`Plan: 21 to add`: los 16 del servicio del Encuentro 7 y 5 de telemetría (el grupo de registros, el permiso para escribir en él, dos alarmas y un panel). Tarda unos **3 minutos** por el balanceador.

```bash
terraform -chdir=infra output
```

Los mismos recursos, en la consola de CloudWatch (región `us-east-2`): **Alarmas** lista las dos; **Paneles → `reservas-canchas-e8-demostracion`** muestra el estado de las alarmas, el tráfico, los errores con la línea del umbral, la latencia, los servidores sanos y los últimos 5xx de los registros.

**A los dos o tres minutos llega el primer aviso:** `ALARM: "reservas-canchas-e8-demostracion-sin-servidor-sano"`. Es correcto: todavía no corre ninguna versión, así que el balanceador no tiene ningún servidor sano. Una alarma que nunca has visto sonar no está probada.

## 7. Publicar y desplegar `v1.7.0`

```bash
gh workflow run publicar.yml -f version=v1.7.0
gh workflow run publicar.yml -f version=v1.7.1
gh workflow run publicar.yml -f version=v1.7.2
gh workflow run desplegar.yml -f version=v1.7.0
```

El resumen de `desplegar` dice ahora a dónde van los registros:

```
── Antes
  …
  registros           /reservas-canchas-e8/demostracion/app
…
RESULTADO desplegada v1.7.0 (verificada con una operación real)
```

En un par de minutos llega `OK: "…-sin-servidor-sano"`: el balanceador ya ve un servidor sano.

## 8. Ver las señales

**Sin tráfico no hay señales.** En otra terminal, simula usuarios y déjalo corriendo:

```bash
bash scripts/trafico.sh "$(terraform -chdir=infra output -raw url)"
```

```
20:31:05  POST cancha=1 18:00    201 reservada   (Camila)
20:31:06  POST cancha=2 07:00    400 dato inválido (4xx: del usuario)   (Mateo)
20:31:07  POST cancha=1 18:00    409 ocupada (4xx: normal)   (Laura)
```

**Los registros, en vivo** (Ctrl+C para salir):

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --follow --format short
```

**Seguir una petición.** Haz una y mira la cabecera `X-Id-Peticion`:

```bash
curl -si "$(terraform -chdir=infra output -raw url)/reservas" | grep -i x-id-peticion
# X-Id-Peticion: 1-6750a1b2-0a1b2c3d4e5f60718293a4b5
```

Búscala entre todas las demás:

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --since 10m --format short \
  --filter-pattern '{ $.id_peticion = "1-6750a1b2-0a1b2c3d4e5f60718293a4b5" }'
```

Sale **una** línea: la de tu petición, con su estado y su duración. El filtro `{ $.campo … }` funciona porque cada línea es JSON.

**Las alarmas:**

```bash
aws cloudwatch describe-alarms --region us-east-2 --alarm-name-prefix reservas-canchas-e8-demostracion \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

Las dos en `OK`. **Las métricas** se ven en el panel (consola de CloudWatch → Paneles → `reservas-canchas-e8-demostracion`).

## 9. Una falla controlada

Con el tráfico corriendo, despliega la versión con la tarifa:

```bash
gh workflow run desplegar.yml -f version=v1.7.1
```

```
── 2. Arrancar v1.7.1 y comprobar
  salud     GET /salud → 200  {"estado": "ok", "version": "1.7.1"}
  entrada   POST /reservas cancha=3 hora=21:00
  obtenido  201  {"id": …, "tarifa": 80000, "version": "1.7.1"}
RESULTADO desplegada v1.7.1 (verificada con una operación real)
```

La comprobación pasó, `/salud` responde `200` y el balanceador ve el servidor sano. Mira la terminal del tráfico:

```
20:36:12  POST cancha=2 08:00    500 ERROR DEL SERVICIO   (Sofía)
```

En dos o tres minutos llega `ALARM: "reservas-canchas-e8-demostracion-errores-5xx"`.

## 10. Responder con el runbook

Abre [`RUNBOOK.md`](RUNBOOK.md), sección **errores-5xx**, y síguelo paso a paso. Mejor aún: **que lo siga otra persona** y te diga dónde se trabó. Lo que va a encontrar:

| Paso | Lo que ve |
|---|---|
| 1 · ¿Sigue pasando? | `ALARM`, con 5 o 6 errores por minuto |
| 2 · ¿Está vivo? | `/salud` → `200`, versión `1.7.1`: fallan **algunas** peticiones |
| 3 · ¿Qué falla? | Solo `POST /reservas` con `hora` `08:00` o `09:00`; `error: KeyError('08:00')`, `donde: tarifa:14` |
| 4 · ¿Qué cambió? | `v1.7.1` se desplegó dos minutos antes; con `v1.7.0` no había 5xx; `tarifa` es código nuevo |
| 6 · Decidir | Revertir a `v1.7.0` |
| 7 · Verificar | `POST` a las `08:00` → `201`; la alarma vuelve a `OK` |

```bash
gh workflow run desplegar.yml -f version=v1.7.0
```

Revertir **mitiga**: los usuarios dejan de ver errores. La causa sigue en el código.

## 11. Corregir: la prueba que faltaba

`v1.7.2` corrige la tarifa y agrega una prueba que recorre **todas** las horas válidas. Con esa prueba, `v1.7.1` no habría pasado la integración continua:

```bash
python3 -m unittest discover -s tests -v       # test_toda_hora_valida_tiene_tarifa
gh workflow run desplegar.yml -f version=v1.7.2
```

Es el último paso del registro del incidente (paso 8 del runbook): lo que evita que se repita.

## 12. Guardar la evidencia y limpiar

Al destruir, **el grupo de registros se borra con todo lo que tiene**. Si los necesitas para la auditoría (Encuentro 9), guárdalos antes:

```bash
aws logs tail /reservas-canchas-e8/demostracion/app --region us-east-2 --since 3h --format short > evidencia-registros.txt
```

Detén el tráfico (Ctrl+C) y destruye:

```bash
terraform -chdir=infra destroy -var "acceso_cidr=$(curl -s https://checkip.amazonaws.com)/32"
```

`21 destroyed`. **El balanceador cobra por hora.** La base, el secreto y tu suscripción se quedan. Al final del curso, como en el Encuentro 7 (y el tema de alertas se borra con la base).

---

## Día de caos: la consola de fallas (Encuentro 10)

`v1.8.0` agrega una página en la raíz del servicio (`/`): se reserva una cancha y, con un botón, **se inyecta una falla**. Varias personas a la vez, sin pull request: el servicio se rompe en vivo y quien está de guardia lo levanta con [`RUNBOOK.md`](RUNBOOK.md) (empieza por «Día de caos»).

| Botón | Qué hace | ¿Avisa? |
|---|---|---|
| 💥 Errores al reservar | La mitad de las reservas responde `500` | `errores-5xx`, en 1 a 2 minutos |
| 🔥 Caída total | Todo responde `503`, `/salud` incluida | `errores-5xx` y `sin-servidor-sano` |
| 🐢 Lentitud | `/reservas` tarda 3 segundos | No: no hay alarma de latencia |
| 🔌 Tumbar el proceso | El proceso termina; Docker lo vuelve a arrancar (y se llevan las otras fallas) | No |
| 🗑 Borrar los datos | Borra todas las reservas | No, y no se recuperan: no hay respaldo |

Las fallas solo se pueden inyectar con una **ronda abierta**. La ronda la abre, la cierra y la marca recuperada quien tiene el token de administración, en `/#admin`. El marcador mide cuánto se tardó en recuperar cada ronda: desde la primera falla hasta la verificación.

**Las alarmas, más rápidas.** `errores-5xx` ya no lee las métricas del balanceador (llegan con unos 3 minutos de retraso): cuenta los 5xx en los registros de la app con un filtro de métrica, y suena con **un** minuto malo. `sin-servidor-sano` sigue en el balanceador, con un minuto en lugar de dos. Sonar antes tiene un precio: también puede sonar por un pico suelto.

**Para que entre el grupo**, el balanceador se abre a todo internet **solo durante la clase**. No se hace aflojando `acceso_cidr` (sigue prohibiendo `0.0.0.0/0`): es una regla aparte que solo existe si se pide.

```bash
gh workflow run desplegar.yml -f version=v1.8.0
terraform -chdir=infra apply -var "acceso_cidr=$(curl -s https://checkip.amazonaws.com)/32" -var abrir_al_publico=true    # 1 to add
terraform -chdir=infra output -raw url                                                                                    # la dirección para el grupo
```

Al terminar, se cierra igual (`1 to destroy`), o se destruye todo como en el paso 12:

```bash
terraform -chdir=infra apply -var "acceso_cidr=$(curl -s https://checkip.amazonaws.com)/32" -var abrir_al_publico=false
```

⚠ El servicio es HTTP, sin cifrar: el token de administración viaja en claro mientras está abierto. Es un token de demostración; cámbialo después (paso 5) si vas a reutilizar la cuenta.

## Lo mismo sin nube

Las señales de la app no dependen de AWS: en tu equipo, con Docker y `jq`.

```bash
docker build -t reservas:local .
docker run -d --name reservas -p 8080:8000 -e TOKEN_ADMIN=local \
  -v reservas-datos:/data reservas:local
bash scripts/trafico.sh http://localhost:8080          # en otra terminal
docker logs -f reservas | jq -c 'select(.estado >= 400)'
```

El volumen `reservas-datos` guarda la base en `/data`, como hace el despliegue en AWS. Sin él, toda reserva responde `500` (`unable to open database file`) aunque `/salud` diga `ok`: la salud no abre la base.

Sirve para razonar y practicar: filtrar, seguir un id, distinguir 4xx de 5xx. **No** es una alerta: nadie se entera si no está mirando.

Con `v1.8.0` (o `main`), la consola de fallas está en http://localhost:8080 y su administración en http://localhost:8080/#admin, con el token `local`. Para que «tumbar el proceso» se levante solo, como en AWS, agrega `--restart unless-stopped` al `docker run`.

## Practicar con registros ficticios

`ejemplos/registros.jsonl` son registros **inventados** de dos componentes (el balanceador y la app) con una petición lenta, un reinicio y un error. Con `jq`:

```bash
jq -c 'select(.id_peticion == "1-67509c15-a3f04b2c9d8e7f6a5b7f3a21")' ejemplos/registros.jsonl   # seguir una petición
jq -c 'select((.duracion_ms // 0) > 1000)' ejemplos/registros.jsonl                              # las lentas
jq -c 'select(.evento == "arranque" or (.estado_balanceador // 0) >= 500)' ejemplos/registros.jsonl
```

Preguntas: ¿cuál fue la más lenta y en qué componente se fue el tiempo? ¿Qué pasó a las 20:14:29? ¿Por qué falló la de las 20:14:38? ¿Qué **no** puedes concluir?

## Llevarlo a tu proyecto

1. **Una señal ligada a tu criterio de aceptación.** Si tu criterio es "una reserva se crea en menos de 1 segundo", tu señal mide eso: los 5xx de crear y su duración. No la CPU.
2. **Registros que sirvan:** una línea por evento, con momento en UTC, un id, el resultado y la versión. Sin secretos ni datos personales. En Python basta `print(json.dumps(...))`; en Node, `console.log(JSON.stringify(...))`.
3. **Una falla controlada y segura:** una versión con un error conocido, un contenedor detenido, una dependencia apagada. Que puedas provocarla y deshacerla.
4. **Un runbook con una comprobación inicial** y que **otra persona** lo siga. Anota dónde se trabó.
5. **Los límites:** qué no observas. Escríbelo.

Si tu proyecto no está en AWS: Docker y `docker logs`, el panel de logs de tu plataforma (Render, Railway, Fly…), o Grafana y Loki en Compose. La pregunta es la misma: ¿qué señal te avisa, dónde miras y qué haces?

## Qué se verificó

**En local (3 de diciembre de 2026):** las 17 pruebas pasan en `v1.7.2`; la prueba nueva falla contra `v1.7.1` (`KeyError: '08:00'`). Con Docker: `v1.7.0` registra una línea JSON por petición y devuelve `X-Id-Peticion` (reutiliza `X-Amzn-Trace-Id` si viene); `v1.7.1` pasa `comprobacion.sh` y responde `500` con `KeyError('08:00')` y `donde: tarifa:14` a una reserva de las 08:00. `terraform validate` pasa en `base/` e `infra/`.

**En AWS (4 de diciembre de 2026, ensayo y clase; repetido el 10 de diciembre):** `apply` con `21 to add`; `v1.7.0` desplegada y verificada; `v1.7.1` pasa la comprobación y responde `500` a las 08:00 y 09:00; la alarma `errores-5xx` sonó unos 5 minutos después del despliegue (las métricas del balanceador llegan con unos 3 minutos de retraso); revertir a `v1.7.0` tomó 27 segundos y la reserva de las 08:00 volvió a dar `201`; `destroy` con `21 destroyed`. Las ejecuciones están en la pestaña Actions del repositorio.

**Día de caos (`v1.8.0`, ensayo en AWS del 10 al 11 de diciembre):** `apply` con `22 to add` (2 min 37 s); 29 pruebas en verde en GitHub; con 💥, `errores-5xx` en `ALARM` a 1 min 47 s (antes, unos 5 minutos); recuperación con un contenedor limpio en 32 s y reserva `201`; la consola rechazó marcar la ronda recuperada con la falla todavía activa; con 🔥, `errores-5xx` a 1 min 31 s y `sin-servidor-sano` a 3 min 22 s; 🐢 3,2 s por consulta sin alarma; 🔌 sin que `/salud` dejara de responder (solo un `arranque` en los registros); 🗑 de 30 reservas a 0 sin alarma; `abrir_al_publico` agrega y quita una sola regla; `destroy` con `22 destroyed` (56 s). El pull request #1 vuelve a meter el defecto de `v1.7.1` y `pruebas` lo detiene en rojo. ZAP (escaneo base, en local): `FAIL-NEW: 0  WARN-NEW: 8  PASS: 60`, pero solo recorrió 3 direcciones: no ve la API que pide el JavaScript de la página.

**Auditoría (Encuentro 9, 8 de diciembre):** desde un clon limpio, el arranque sin nube fallaba porque al `docker run` le faltaba el volumen (corregido arriba), las pruebas solo corrían al publicar una etiqueta (ahora también en cada pull request: `.github/workflows/pruebas.yml`) y este apartado decía 16 pruebas: son 17. La versión auditada quedó con la etiqueta `auditoria-e9`.

## Qué NO demuestra

- **Trazas.** Hay un solo servicio: el `id_peticion` sigue una petición, pero nada mide cuánto tarda cada paso dentro de ella. Con OpenTelemetry y X-Ray se vería; aquí no se instrumentó.
- **Lo que pasa dentro de SQLite, el volumen, la memoria y el disco del servidor.** CloudWatch no los mide sin un agente.
- **Los registros del balanceador.** Existen (registros de acceso en S3), pero llegan cada 5 minutos y no se activaron.
- **Registros completos.** Si CloudWatch no responde, Docker descarta registros para no detener la app (`mode=non-blocking`).
- **Una guardia real.** El aviso llega a un correo; nadie está de turno ni hay escalamiento.
- **Detección de anomalías.** Los umbrales son fijos (3 errores por minuto); CloudWatch puede aprender lo normal, pero no se configuró.
