# ─── TU PROYECTO ─── El único archivo de configuración que cambias para usar la plantilla.
# infra/ y GitHub reciben estos valores desde las salidas de esta capa: no los copies a mano.

# Nombre corto (minúsculas y guiones). Nombra el bucket del estado, el repositorio ECR,
# los roles y la etiqueta Proyecto de todo lo que se crea.
proyecto = "reservas-canchas-e8"

region = "us-east-2"

# Tu repositorio en GitHub (dueño/nombre).
repositorio_github = "santiagohenao97/demo-e8-aws"

# Cómo se presenta tu repositorio ante AWS. GitHub incluye los ID numéricos del dueño y del
# repositorio: si alguien borra el repo y crea otro con el mismo nombre, NO hereda el acceso.
# Cópialo de:  gh api repos/<dueño>/<repositorio>/actions/oidc/customization/sub --jq .sub_claim_prefix
sujeto_github = "repo:santiagohenao97@51752344/demo-e8-aws@1483968109"

# Entorno: también es el nombre del entorno de GitHub desde el que se despliega.
entorno = "demostracion"

# Una cuenta de AWS admite UN solo proveedor OIDC de GitHub. Compruébalo con:
#   aws iam list-open-id-connect-providers
# Si ya aparece token.actions.githubusercontent.com, pon false.
crear_proveedor_oidc = false
