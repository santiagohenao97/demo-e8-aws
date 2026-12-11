"""API mínima de reservas de canchas barriales. Solo biblioteca estándar. Datos sintéticos."""
import hmac, json, os, random, re, sqlite3, threading, time, traceback, uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "1.8.0"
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
    # Encuentro 10: las rondas y las fallas inyectadas se guardan en la base, no en memoria,
    # para que el marcador sobreviva a los reinicios y a los despliegues.
    con.execute("CREATE TABLE IF NOT EXISTS rondas (numero INTEGER PRIMARY KEY, abierta TEXT, cerrada TEXT, primera_falla TEXT, recuperada TEXT)")
    con.execute("CREATE TABLE IF NOT EXISTS fallas (id INTEGER PRIMARY KEY, ronda INT, momento TEXT, quien TEXT, tipo TEXT)")
    return con


# ─── CONSOLA DE FALLAS (Encuentro 10) ───
# Fallas controladas que cualquiera dispara con un botón mientras una ronda está abierta.
# Las que cambian el comportamiento (errores, caída, lentitud) viven EN MEMORIA: un contenedor
# nuevo (un despliegue, un reinicio) arranca sin ellas. Las que tocan datos (borrar) no se deshacen así.
FALLAS = {
    "errores": "Errores al reservar",   # la mitad de las reservas responde 500
    "caida": "Caída total",             # todo (salud incluida) responde 503
    "lentitud": "Lentitud",             # /reservas tarda 3 segundos
    "tumbar": "Tumbar el proceso",      # el proceso termina; Docker lo vuelve a arrancar
    "borrar": "Borrar los datos",       # se borran todas las reservas
}
EN_MEMORIA = ("errores", "caida", "lentitud")
ACTIVAS = {}                            # tipo -> {"quien": ..., "desde": ...}
ESPERA_LENTITUD = 3.0
_cerrojo = threading.Lock()


def ahora_utc():
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def segundos_entre(desde, hasta):
    """Segundos entre dos momentos ISO en UTC (o None si falta alguno)."""
    if not desde or not hasta:
        return None
    a = datetime.fromisoformat(desde.replace("Z", "+00:00"))
    b = datetime.fromisoformat(hasta.replace("Z", "+00:00"))
    return int((b - a).total_seconds())


def validar_falla(d):
    """Devuelve ((tipo, quien), error)."""
    tipo = str(d.get("tipo", ""))
    if tipo not in FALLAS:
        return None, "tipo debe ser uno de: " + ", ".join(FALLAS)
    quien = str(d.get("quien", "")).strip()
    if not quien or len(quien) > 20:
        return None, "quien es obligatorio (máximo 20 caracteres)"
    return (tipo, quien), None


def ronda_actual(con):
    fila = con.execute("SELECT numero, abierta, cerrada, primera_falla, recuperada FROM rondas ORDER BY numero DESC LIMIT 1").fetchone()
    return dict(zip(("numero", "abierta", "cerrada", "primera_falla", "recuperada"), fila)) if fila else None


def cambiar_ronda(con, accion, momento, activas=()):
    """abrir → se puede romper · cerrar → nadie más rompe, empieza la respuesta · recuperada → se detiene el reloj.
    'activas' son las fallas que siguen en memoria: con alguna, la ronda NO se puede dar por recuperada.
    Devuelve (ronda, error)."""
    r = ronda_actual(con)
    with con:
        if accion == "abrir":
            if r and not r["cerrada"]:
                return None, "la ronda %d ya está abierta" % r["numero"]
            con.execute("INSERT INTO rondas (abierta) VALUES (?)", (momento,))
        elif accion == "cerrar":
            if not r or r["cerrada"]:
                return None, "no hay ninguna ronda abierta"
            con.execute("UPDATE rondas SET cerrada=? WHERE numero=?", (momento, r["numero"]))
        elif accion == "recuperada":
            if not r or not r["cerrada"] or r["recuperada"]:
                return None, "primero se cierra la ronda; y se marca recuperada una sola vez"
            if activas:
                return None, "todavía hay fallas activas (%s): primero un contenedor limpio" % ", ".join(sorted(activas))
            con.execute("UPDATE rondas SET recuperada=? WHERE numero=?", (momento, r["numero"]))
        else:
            return None, "accion debe ser abrir, cerrar o recuperada"
    return ronda_actual(con), None


def anotar_falla(con, tipo, quien, momento):
    """Anota la falla en la ronda abierta. Devuelve (ronda, error)."""
    r = ronda_actual(con)
    if not r or r["cerrada"]:
        return None, "la ronda está cerrada: espera a que el profesor abra la siguiente"
    with con:
        con.execute("INSERT INTO fallas (ronda, momento, quien, tipo) VALUES (?,?,?,?)", (r["numero"], momento, quien, tipo))
        if not r["primera_falla"]:
            con.execute("UPDATE rondas SET primera_falla=? WHERE numero=?", (momento, r["numero"]))
    return ronda_actual(con), None


def estado_consola(con):
    """Lo que muestra la consola: la ronda, las fallas activas, las últimas fallas y el marcador."""
    rondas = con.execute("SELECT numero, abierta, cerrada, primera_falla, recuperada FROM rondas ORDER BY numero").fetchall()
    marcador = []
    for numero, abierta, cerrada, primera, recuperada in rondas:
        n = con.execute("SELECT COUNT(*) FROM fallas WHERE ronda=?", (numero,)).fetchone()[0]
        marcador.append({"ronda": numero, "fallas": n, "recuperacion_s": segundos_entre(primera, recuperada)})
    ultimas = con.execute("SELECT momento, quien, tipo, ronda FROM fallas ORDER BY id DESC LIMIT 12").fetchall()
    with _cerrojo:
        activas = {t: dict(v) for t, v in ACTIVAS.items()}
    return {
        "version": VERSION,
        "ahora": ahora_utc(),
        "ronda": ronda_actual(con),
        "activas": activas,
        "ultimas": [{"momento": m, "quien": q, "tipo": t, "nombre": FALLAS.get(t, t), "ronda": r} for m, q, t, r in ultimas],
        "marcador": marcador,
        "fallas": FALLAS,
    }


def activa(tipo):
    with _cerrojo:
        return tipo in ACTIVAS


MAX_CUERPO = 4096  # bytes
CONSOLA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "consola.html")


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
    def _send(self, code, body, tipo="application/json; charset=utf-8"):
        self.estado = code
        raw = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", tipo)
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

    def _falla_de_servicio(self):
        """Las fallas inyectadas que afectan al servicio. La consola (/ y /consola) nunca se afecta:
        así se puede seguir rompiendo y viendo qué pasa."""
        if activa("caida"):
            self.contexto = {"falla": "caida"}
            self._send(503, {"error": "servicio no disponible", "id_peticion": self.id})
            return True
        if activa("lentitud") and self.path.startswith("/reservas"):
            self.contexto = {"falla": "lentitud"}
            time.sleep(ESPERA_LENTITUD)
        return False

    def _get(self):
        if self.path in ("/", "/index.html"):
            with open(CONSOLA, "rb") as f:
                return self._send(200, f.read(), "text/html; charset=utf-8")
        if self.path == "/consola":
            con = db()
            try:
                return self._send(200, estado_consola(con))
            finally:
                con.close()
        if self._falla_de_servicio():
            return
        if self.path == "/salud":
            return self._send(200, {"estado": "ok", "version": VERSION})
        if self.path == "/reservas":
            con = db()
            rows = con.execute("SELECT id,cancha,hora,nombre FROM reservas ORDER BY cancha,hora").fetchall()
            return self._send(200, [dict(zip(("id", "cancha", "hora", "nombre"), r)) for r in rows])
        self._send(404, {"error": "no existe"})

    def _leer_json(self):
        """Lee el cuerpo JSON. Un cuerpo de más de 4 KB no se lee: así nadie agota la memoria
        del servidor con un POST gigante (ninguna petición legítima pasa de unos cientos de bytes)."""
        n = int(self.headers.get("Content-Length", 0) or 0)
        if n < 0 or n > MAX_CUERPO:
            raise ValueError("cuerpo demasiado grande")
        return json.loads(self.rfile.read(n) or b"{}")

    def _post(self):
        if self.path == "/consola/fallas":
            return self._inyectar()
        if self.path == "/consola/ronda":
            return self._ronda()
        if self.path != "/reservas":
            return self._send(404, {"error": "no existe"})
        try:
            datos = self._leer_json()
        except ValueError:
            return self._send(400, {"error": "JSON inválido"})
        if self._falla_de_servicio():
            return
        d, err = validar(datos)
        if err:
            return self._send(400, {"error": err})
        self.contexto = {"cancha": d["cancha"], "hora": d["hora"]}
        if activa("errores") and random.random() < 0.5:
            self.contexto["falla"] = "errores"
            raise RuntimeError("falla inyectada desde la consola: errores al reservar")
        precio = tarifa(d["hora"])
        nueva = crear_reserva(d)
        if nueva is None:
            return self._send(409, {"error": "esa cancha ya está reservada a esa hora"})
        self._send(201, dict(id=nueva, **d, tarifa=precio, version=VERSION))

    def _inyectar(self):
        try:
            datos = self._leer_json()
        except ValueError:
            return self._send(400, {"error": "JSON inválido"})
        f, err = validar_falla(datos)
        if err:
            return self._send(400, {"error": err})
        tipo, quien = f
        self.contexto = {"falla": tipo}
        if tipo in EN_MEMORIA and activa(tipo):
            return self._send(200, {"falla": tipo, "resultado": "ya estaba activa"})
        momento = ahora_utc()
        con = db()
        try:
            ronda, err = anotar_falla(con, tipo, quien, momento)
            if err:
                return self._send(409, {"error": err})
            if tipo in EN_MEMORIA:
                with _cerrojo:
                    ACTIVAS[tipo] = {"quien": quien, "desde": momento}
            elif tipo == "borrar":
                with con:
                    con.execute("DELETE FROM reservas")
        finally:
            con.close()
        # En el registro queda QUÉ falla y en qué ronda; el nombre de quien la disparó, no (dato personal).
        registrar("aviso", "falla_inyectada", tipo=tipo, ronda=ronda["numero"])
        if tipo == "tumbar":
            # Responde primero y termina después: Docker (--restart unless-stopped) lo vuelve a arrancar.
            threading.Timer(0.3, os._exit, args=(1,)).start()
        self._send(200, {"falla": tipo, "resultado": "inyectada", "ronda": ronda["numero"]})

    def _ronda(self):
        if not autorizado(self.headers.get("Authorization"), os.environ.get("TOKEN_ADMIN", "")):
            return self._send(401, {"error": "abrir y cerrar rondas requiere el token de administración"})
        try:
            accion = str(self._leer_json().get("accion", ""))
        except ValueError:
            return self._send(400, {"error": "JSON inválido"})
        con = db()
        try:
            with _cerrojo:
                activas = list(ACTIVAS)
            ronda, err = cambiar_ronda(con, accion, ahora_utc(), activas)
        finally:
            con.close()
        if err:
            return self._send(409, {"error": err})
        registrar("info", "ronda", accion=accion, ronda=ronda["numero"])
        self._send(200, ronda)

    def _delete(self):
        if self._falla_de_servicio():
            return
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
