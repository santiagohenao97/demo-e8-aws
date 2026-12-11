import os, tempfile, unittest
from app.main import FALLAS, anotar_falla, cambiar_ronda, db, estado_consola, segundos_entre, validar_falla


class ValidarFalla(unittest.TestCase):
    def test_falla_valida(self):
        f, e = validar_falla({"tipo": "errores", "quien": " Ana "})
        self.assertIsNone(e)
        self.assertEqual(f, ("errores", "Ana"))

    def test_tipo_inexistente(self):
        self.assertIsNotNone(validar_falla({"tipo": "apagar-aws", "quien": "Ana"})[1])

    def test_sin_nombre(self):
        self.assertIsNotNone(validar_falla({"tipo": "errores", "quien": "  "})[1])

    def test_nombre_largo(self):
        self.assertIsNotNone(validar_falla({"tipo": "errores", "quien": "x" * 21})[1])

    def test_son_cinco_fallas(self):
        self.assertEqual(set(FALLAS), {"errores", "caida", "lentitud", "tumbar", "borrar"})


class Rondas(unittest.TestCase):
    def setUp(self):
        self.carpeta = tempfile.TemporaryDirectory()
        self.antes = os.environ.get("DATABASE_PATH")
        os.environ["DATABASE_PATH"] = os.path.join(self.carpeta.name, "reservas.db")
        self.con = db()

    def tearDown(self):
        self.con.close()
        os.environ.pop("DATABASE_PATH")
        if self.antes is not None:
            os.environ["DATABASE_PATH"] = self.antes
        self.carpeta.cleanup()

    def test_sin_ronda_abierta_nadie_rompe(self):
        self.assertIsNotNone(anotar_falla(self.con, "errores", "Ana", "2026-12-11T20:00:00Z")[1])

    def test_una_ronda_completa_mide_la_recuperacion(self):
        cambiar_ronda(self.con, "abrir", "2026-12-11T20:00:00Z")
        anotar_falla(self.con, "errores", "Ana", "2026-12-11T20:00:30Z")
        anotar_falla(self.con, "caida", "Luis", "2026-12-11T20:01:00Z")
        cambiar_ronda(self.con, "cerrar", "2026-12-11T20:02:00Z")
        self.assertIsNotNone(anotar_falla(self.con, "lentitud", "Eva", "2026-12-11T20:02:10Z")[1])  # cerrada: no entra
        ronda, e = cambiar_ronda(self.con, "recuperada", "2026-12-11T20:04:00Z")
        self.assertIsNone(e)
        m = estado_consola(self.con)["marcador"][0]
        self.assertEqual(m["fallas"], 2)
        self.assertEqual(m["recuperacion_s"], 210)  # desde la PRIMERA falla (20:00:30) hasta verificar (20:04:00)

    def test_no_se_da_por_recuperada_con_fallas_activas(self):
        cambiar_ronda(self.con, "abrir", "2026-12-11T20:00:00Z")
        anotar_falla(self.con, "caida", "Eva", "2026-12-11T20:00:10Z")
        cambiar_ronda(self.con, "cerrar", "2026-12-11T20:01:00Z")
        ronda, e = cambiar_ronda(self.con, "recuperada", "2026-12-11T20:02:00Z", activas=["caida"])
        self.assertIsNotNone(e)
        self.assertIn("caida", e)
        self.assertIsNone(cambiar_ronda(self.con, "recuperada", "2026-12-11T20:03:00Z", activas=[])[1])

    def test_no_se_abren_dos_rondas_a_la_vez(self):
        cambiar_ronda(self.con, "abrir", "2026-12-11T20:00:00Z")
        self.assertIsNotNone(cambiar_ronda(self.con, "abrir", "2026-12-11T20:00:05Z")[1])

    def test_no_se_recupera_una_ronda_abierta(self):
        cambiar_ronda(self.con, "abrir", "2026-12-11T20:00:00Z")
        self.assertIsNotNone(cambiar_ronda(self.con, "recuperada", "2026-12-11T20:01:00Z")[1])

    def test_accion_desconocida(self):
        self.assertIsNotNone(cambiar_ronda(self.con, "borrar-todo", "2026-12-11T20:00:00Z")[1])

    def test_segundos_entre(self):
        self.assertEqual(segundos_entre("2026-12-11T20:00:00Z", "2026-12-11T20:03:41Z"), 221)
        self.assertIsNone(segundos_entre(None, "2026-12-11T20:03:41Z"))


if __name__ == "__main__":
    unittest.main()
