import io, json, os, tempfile, unittest
from contextlib import redirect_stdout
from app.main import autorizado, crear_reserva, id_de_peticion, registrar, tarifa, validar


class Validacion(unittest.TestCase):
    def test_reserva_valida(self):
        d, e = validar({"cancha": 2, "hora": "18:00", "nombre": "Camila"})
        self.assertIsNone(e)
        self.assertEqual(d["cancha"], 2)

    def test_cancha_inexistente(self):
        self.assertIsNotNone(validar({"cancha": 9, "hora": "18:00", "nombre": "Camila"})[1])

    def test_hora_fuera_de_rango(self):
        self.assertIsNotNone(validar({"cancha": 1, "hora": "23:00", "nombre": "Camila"})[1])

    def test_nombre_vacio(self):
        self.assertIsNotNone(validar({"cancha": 1, "hora": "10:00", "nombre": " "})[1])


class Tarifa(unittest.TestCase):
    def test_diurna(self):
        self.assertEqual(tarifa("10:00"), 60000)

    def test_nocturna(self):
        self.assertEqual(tarifa("21:00"), 80000)

    def test_toda_hora_valida_tiene_tarifa(self):
        # La prueba que faltaba en v1.7.1: 08:00 y 09:00 pasaban la validación y no tenían tarifa (500).
        for h in range(8, 22):
            hora = "%02d:00" % h
            self.assertIsNone(validar({"cancha": 1, "hora": hora, "nombre": "x"})[1])
            self.assertIn(tarifa(hora), (60000, 80000), hora)


class Autorizacion(unittest.TestCase):
    def test_token_correcto(self):
        self.assertTrue(autorizado("Bearer secreto", "secreto"))

    def test_sin_cabecera(self):
        self.assertFalse(autorizado(None, "secreto"))

    def test_token_equivocado(self):
        self.assertFalse(autorizado("Bearer otro", "secreto"))

    def test_sin_token_configurado_nadie_borra(self):
        self.assertFalse(autorizado("Bearer ", ""))


class Registros(unittest.TestCase):
    def test_usa_el_id_del_balanceador(self):
        cab = {"X-Amzn-Trace-Id": "Root=1-6750a1b2-0a1b2c3d4e5f60718293a4b5"}
        self.assertEqual(id_de_peticion(cab), "1-6750a1b2-0a1b2c3d4e5f60718293a4b5")

    def test_acepta_un_id_propio(self):
        self.assertEqual(id_de_peticion({"X-Id-Peticion": "comprobacion-1"}), "comprobacion-1")

    def test_rechaza_un_id_con_caracteres_raros(self):
        self.assertNotEqual(id_de_peticion({"X-Id-Peticion": "a b\n{}"}), "a b\n{}")

    def test_sin_cabeceras_crea_uno(self):
        self.assertEqual(len(id_de_peticion({})), 16)

    def test_una_linea_json_con_momento_y_version(self):
        salida = io.StringIO()
        with redirect_stdout(salida):
            registrar("info", "peticion", id_peticion="abc", estado=201)
        linea = json.loads(salida.getvalue())
        self.assertEqual(linea["estado"], 201)
        self.assertTrue(linea["momento"].endswith("Z"))  # UTC
        self.assertIn("version", linea)


if __name__ == "__main__":
    unittest.main()


class BaseDeDatos(unittest.TestCase):
    def setUp(self):
        self.carpeta = tempfile.TemporaryDirectory()
        self.antes = os.environ.get("DATABASE_PATH")
        os.environ["DATABASE_PATH"] = os.path.join(self.carpeta.name, "reservas.db")

    def tearDown(self):
        os.environ.pop("DATABASE_PATH")
        if self.antes is not None:
            os.environ["DATABASE_PATH"] = self.antes
        self.carpeta.cleanup()

    def test_una_reserva_repetida_no_bloquea_las_siguientes(self):
        self.assertIsNotNone(crear_reserva({"cancha": 1, "hora": "10:00", "nombre": "Camila"}))
        self.assertIsNone(crear_reserva({"cancha": 1, "hora": "10:00", "nombre": "Mateo"}))   # ocupada: 409
        self.assertIsNotNone(crear_reserva({"cancha": 1, "hora": "11:00", "nombre": "Laura"}))  # antes: database is locked
