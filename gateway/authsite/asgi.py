"""Single ASGI endpoint: Django authentication paths, authenticated notebook proxy."""
import os
from django.core.asgi import get_asgi_application
from .proxy import JupyterGateway

os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'authsite.settings')
application = JupyterGateway(get_asgi_application())
