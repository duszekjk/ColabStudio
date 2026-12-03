from django.contrib.auth import views as auth_views
from django.urls import path
from django.http import HttpResponse

urlpatterns = [
    path('auth/login/', auth_views.LoginView.as_view(template_name='login.html'), name='login'),
    path('auth/logout/', auth_views.LogoutView.as_view(), name='logout'),
    path('auth/health/', lambda request: HttpResponse('ok', content_type='text/plain'), name='health'),
]
