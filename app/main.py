"""API mínima de reservas de canchas barriales. Solo biblioteca estándar. Datos sintéticos."""
import hmac, json, os, re, sqlite3, time, traceback, uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "1.7.2"
HORA = re.compile(r"^(0[8-9]|1[0-9]|2[0-1]):00$")  # horas en punto, 08:00 a 21:00

# Tarifa por hora, en pesos: diurna hasta las 17:00, nocturna desde las 18:00.
TARIFA = {"%02d:00" % h: (60000 if h < 18 else 80000) for h in range(8, 22)}  # de 08:00 a 21:00, como HORA


def tarifa(hora):
    return TARIFA[hora]


def validar(d):
    """Devuelve (datos_limpios, error)."""
    try:
        cancha = int(d.get("cancha"))
    except (TypeError, ValueError):
        return None, "cancha debe ser 1, 2 o 3"
    if cancha not in (1, 2, 3):
        return None, "cancha debe ser 1, 2 o 3"
    hora = str(d.get("hora", ""))
    if not HORA.match(hora):
        return None, "hora debe ser HH:00 entre 08:00 y 21:00"
    nombre = str(d.get("nombre", "")).strip()
    if not nombre or len(nombre) > 40:
        return None, "nombre es obligatorio (máximo 40 caracteres)"
    return {"cancha": cancha, "hora": hora, "nombre": nombre}, None


def autorizado(cabecera, token):
    """Borrar exige 'Authorization: Bearer <token>'. Sin token configurado, nadie borra."""
    if not token:
        return False
    return hmac.compare_digest(cabecera or "", "Bearer " + token)


# ─── REGISTROS ───
# Una línea JSON por evento: una persona la lee y una máquina la filtra ({ $.estado >= 500 }).
# Cada línea dice CUÁNDO (en UTC), QUÉ petición (id), QUÉ resultado (estado, duración) y en QUÉ versión.
# Nunca se registran el token, la cabecera Authorization, el cuerpo completo ni el nombre de quien
# reserva (dato personal). Sí el contexto que ayuda a diagnosticar: la cancha y la hora pedidas.

def registrar(nivel, evento, **campos):
    momento = datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    linea = {"momento": momento, "nivel": nivel, "evento": evento, **campos, "version": VERSION}
    print(json.dumps(linea, ensure_ascii=False), flush=True)


def id_de_peticion(cabeceras):
    """El identificador de correlación de la petición.
    El balanceador de AWS agrega 'X-Amzn-Trace-Id: Root=1-…' a cada petición: se reutiliza.
    Si no viene (en local, o la comprobación del despliegue), se acepta X-Id-Peticion o se crea uno."""
    m = re.search(r"Root=([0-9a-f-]{1,64})", cabeceras.get("X-Amzn-Trace-Id", ""))
    if m:
        return m.group(1)
    propio = cabeceras.get("X-Id-Peticion", "")
    if re.fullmatch(r"[A-Za-z0-9._-]{1,64}", propio):
        return propio
    return uuid.uuid4().hex[:16]


def db():
    path = os.environ.get("DATABASE_PATH") or os.environ.get("DB_PATH", "/data/reservas.db")  # acepta ambos nombres
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE IF NOT EXISTS reservas (id INTEGER PRIMARY KEY, cancha INT, hora TEXT, nombre TEXT, UNIQUE(cancha, hora))")
    return con


def crear_reserva(d):
    """Guarda la reserva y devuelve su id, o None si esa cancha ya está reservada a esa hora."""
    con = db()
    try:
        with con:  # confirma si sale bien; si falla, deshace la transacción
            return con.execute("INSERT INTO reservas (cancha,hora,nombre) VALUES (?,?,?)",
                               (d["cancha"], d["hora"], d["nombre"])).lastrowid
    except sqlite3.IntegrityError:
        return None
    finally:
        con.close()  # sin esto, una reserva repetida deja la base bloqueada para todas las que siguen


class H(BaseHTTPRequestHandler):
    def _send(self, code, body):
        self.estado = code
        raw = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("X-Id-Peticion", self.id)  # quien llama puede citar este id al reportar una falla
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, fmt, *a):
        pass  # cada petición se registra una sola vez, en _atender, como JSON

    def _atender(self, ruta_de):
        """Atiende la petición y deja UNA línea de registro, pase lo que pase."""
        self.id, self.estado, inicio = id_de_peticion(self.headers), None, time.perf_counter()
        self.contexto, error = {}, None
        try:
            ruta_de()
        except Exception as e:  # una falla no prevista: 500 con el id, y el detalle solo en el registro
            ultimo = traceback.extract_tb(e.__traceback__)[-1]
            error = {"error": repr(e), "donde": "%s:%d" % (ultimo.name, ultimo.lineno)}
            if self.estado is None:
                self._send(500, {"error": "error interno", "id_peticion": self.id})
        duracion = round((time.perf_counter() - inicio) * 1000, 1)
        nivel = "error" if (self.estado or 500) >= 500 else "info"
        registrar(nivel, "peticion", id_peticion=self.id, metodo=self.command, ruta=self.path,
                  estado=self.estado, duracion_ms=duracion, **self.contexto, **(error or {}))

    def do_GET(self):
        self._atender(self._get)

    def do_POST(self):
        self._atender(self._post)

    def do_DELETE(self):
        self._atender(self._delete)

    def _get(self):
        if self.path == "/salud":
            return self._send(200, {"estado": "ok", "version": VERSION})
        if self.path == "/reservas":
            con = db()
            rows = con.execute("SELECT id,cancha,hora,nombre FROM reservas ORDER BY cancha,hora").fetchall()
            return self._send(200, [dict(zip(("id", "cancha", "hora", "nombre"), r)) for r in rows])
        self._send(404, {"error": "no existe"})

    def _post(self):
        if self.path != "/reservas":
            return self._send(404, {"error": "no existe"})
        try:
            n = int(self.headers.get("Content-Length", 0))
            datos = json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return self._send(400, {"error": "JSON inválido"})
        d, err = validar(datos)
        if err:
            return self._send(400, {"error": err})
        self.contexto = {"cancha": d["cancha"], "hora": d["hora"]}
        precio = tarifa(d["hora"])
        nueva = crear_reserva(d)
        if nueva is None:
            return self._send(409, {"error": "esa cancha ya está reservada a esa hora"})
        self._send(201, dict(id=nueva, **d, tarifa=precio, version=VERSION))

    def _delete(self):
        m = re.match(r"^/reservas/(\d+)$", self.path)
        if not m:
            return self._send(404, {"error": "no existe"})
        # La red decide DESDE DÓNDE se llega; esto decide QUIÉN puede borrar.
        if not autorizado(self.headers.get("Authorization"), os.environ.get("TOKEN_ADMIN", "")):
            return self._send(401, {"error": "borrar requiere el token de administración"})
        con = db()
        con.execute("DELETE FROM reservas WHERE id=?", (int(m.group(1)),))
        con.commit()
        self._send(200, {"eliminada": int(m.group(1))})


if __name__ == "__main__":
    puerto = int(os.environ.get("PORT", "8000"))
    registrar("info", "arranque", puerto=puerto)  # cada arranque queda registrado: así se ven los reinicios
    if not os.environ.get("TOKEN_ADMIN"):
        registrar("aviso", "sin_token", mensaje="TOKEN_ADMIN vacío: nadie podrá borrar reservas")
    ThreadingHTTPServer(("0.0.0.0", puerto), H).serve_forever()
