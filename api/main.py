"""
ICARE Core Banking — Real FastAPI Backend Application Adapter.
Exposes authoritative REST APIs for Flutter clients directly wrapping Python domain services and Supabase Unit of Work.
"""
from fastapi import FastAPI, Request, HTTPException, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from api.routes import auth
from api.routes.co import dashboard as co_dashboard
from api.routes.co import portfolio as co_portfolio
from api.routes.co import collections as co_collections
from api.routes.co import cashbook as co_cashbook
from api.routes.co import withdrawals as co_withdrawals
from api.routes.co import origination as co_origination
from api.routes.bm import dashboard as bm_dashboard
from api.routes.bm import cashbook as bm_cashbook
from api.routes.bm import approvals as bm_approvals
from api.routes.bm import groups_members as bm_groups_members
from api.routes.bm import stock_inventory as bm_stock_inventory
from api.routes.am import dashboard as am_dashboard
from api.routes.admin import dashboard as admin_dashboard
from api.routes.admin import system as admin_system
from api.routes import audit
from api.routes import users
from api.routes import hr
from api.routes import reports
from api.routes import onboarding
from api.routes import telemetry
from api.routes import transactions
from api.routes import observability
from api.routes import procurement
from api.routes import bf_governance
from api.routes import overdues
from api.routes import finance
from auth.session import get_auth_secret
from database.connection import verify_supabase_credentials
import os
import logging

logger = logging.getLogger("icare.api")

# Initialize Sentry APM if SENTRY_DSN is configured
SENTRY_DSN = os.getenv("SENTRY_DSN", "").strip()
if SENTRY_DSN:
    try:
        import sentry_sdk
        from sentry_sdk.integrations.fastapi import FastApiIntegration
        from sentry_sdk.integrations.starlette import StarletteIntegration

        sentry_sdk.init(
            dsn=SENTRY_DSN,
            integrations=[
                StarletteIntegration(transaction_style="endpoint"),
                FastApiIntegration(transaction_style="endpoint"),
            ],
            traces_sample_rate=float(os.getenv("SENTRY_TRACES_SAMPLE_RATE", "0.2")),
            profiles_sample_rate=float(os.getenv("SENTRY_PROFILES_SAMPLE_RATE", "0.1")),
            environment=os.getenv("ENVIRONMENT", "production"),
            send_default_pii=False,
        )
        logger.info("Sentry APM & error telemetry successfully initialized.")
    except Exception as e:
        logger.warning(f"Sentry APM initialization notice: {e}")

app = FastAPI(
    title="ICARE Core Banking Backend API",
    description="Production adapter for Flutter and web clients, strictly backed by Supabase and Python domain engines.",
    version="1.0.0"
)

@app.on_event("startup")
def verify_security_configuration():
    """
    Validates required production security configuration on startup.
    Fails closed immediately if ICARE_AUTH_SECRET is missing, empty, or whitespace-only.
    Fails closed immediately in production if SUPABASE_SERVICE_ROLE_KEY is missing or invalid.
    """
    get_auth_secret()
    verify_supabase_credentials()

# Security Headers Middleware
from starlette.middleware.base import BaseHTTPMiddleware

class SecurityHeadersMiddleware(BaseHTTPMiddleware):
    """Enforces banking security headers (nosniff, DENY frame options, XSS protection, HSTS)."""
    async def dispatch(self, request: Request, call_next):
        response = await call_next(request)
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["X-XSS-Protection"] = "1; mode=block"
        response.headers["Referrer-Policy"] = "strict-origin-when-cross-origin"
        if os.getenv("ENVIRONMENT", "").lower() != "test":
            response.headers["Strict-Transport-Security"] = "max-age=31536000; includeSubDomains"
        return response

import uuid
import time
from core.logging import request_id_ctx, configure_logging, get_logger
from services.metrics_service import get_metrics_service

configure_logging()
structured_logger = get_logger("icare.api")


class ObservabilityAndTracingMiddleware(BaseHTTPMiddleware):
    """
    Tags each HTTP request with a unique X-Request-ID correlation token,
    records response time and status codes into MetricsService,
    and outputs structured JSON logs with sensitive credential redaction.
    """
    async def dispatch(self, request: Request, call_next):
        req_id = request.headers.get("x-request-id") or f"req-{uuid.uuid4().hex[:12]}"
        token = request_id_ctx.set(req_id)
        start_time = time.monotonic()

        try:
            response = await call_next(request)
            duration_ms = round((time.monotonic() - start_time) * 1000, 2)
            response.headers["X-Request-ID"] = req_id

            # Record into metrics engine
            get_metrics_service().record_request(
                method=request.method,
                path=request.url.path,
                status_code=response.status_code,
                duration_ms=duration_ms
            )

            # Structured logging
            structured_logger.info(
                f"{request.method} {request.url.path} -> {response.status_code} ({duration_ms}ms)",
                extra={
                    "request_id": req_id,
                    "method": request.method,
                    "path": request.url.path,
                    "status_code": response.status_code,
                    "duration_ms": duration_ms
                }
            )
            return response
        except Exception as exc:
            duration_ms = round((time.monotonic() - start_time) * 1000, 2)
            get_metrics_service().record_request(
                method=request.method,
                path=request.url.path,
                status_code=500,
                duration_ms=duration_ms
            )
            structured_logger.error(
                f"{request.method} {request.url.path} -> Unhandled Exception: {exc}",
                exc_info=True,
                extra={
                    "request_id": req_id,
                    "method": request.method,
                    "path": request.url.path,
                    "status_code": 500,
                    "duration_ms": duration_ms
                }
            )
            raise
        finally:
            request_id_ctx.reset(token)


app.add_middleware(ObservabilityAndTracingMiddleware)
app.add_middleware(SecurityHeadersMiddleware)

# Strict CORS configuration
raw_allowed_origins = os.getenv(
    "ALLOWED_ORIGINS",
    "https://icare-banking.vercel.app,https://icare-core.onrender.com,http://localhost:3000,http://localhost:8080,http://127.0.0.1:8080,http://localhost:5000,http://127.0.0.1:5000,http://localhost:8000,http://127.0.0.1:8000,http://10.0.2.2:8000"
)
allowed_origins = [o.strip() for o in raw_allowed_origins.split(",") if o.strip()]

app.add_middleware(
    CORSMiddleware,
    allow_origins=allowed_origins,
    allow_credentials=True,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["*"],
    expose_headers=["X-Request-ID", "X-CSRF-Token"],
)


from api.core.errors import ICAREException, translate_error_to_icare_response
from fastapi.exceptions import RequestValidationError
from services.rbac_scope_service import UnknownRoleError


@app.exception_handler(UnknownRoleError)
async def unknown_role_exception_handler(request: Request, exc: UnknownRoleError):
    return JSONResponse(
        status_code=status.HTTP_403_FORBIDDEN,
        content={
            "error_code": "ROLE_FORBIDDEN",
            "title": "Access Forbidden",
            "message": str(exc),
            "action": "Contact your administrator to verify account role permissions.",
        },
    )


@app.exception_handler(ICAREException)
async def icare_exception_handler(request: Request, exc: ICAREException):
    return JSONResponse(
        status_code=exc.status_code,
        content=exc.to_dict()
    )


@app.exception_handler(HTTPException)
async def http_exception_handler(request: Request, exc: HTTPException):
    err_dict = translate_error_to_icare_response(exc)
    return JSONResponse(
        status_code=exc.status_code,
        content=err_dict,
        headers=exc.headers
    )


@app.exception_handler(RequestValidationError)
async def validation_exception_handler(request: Request, exc: RequestValidationError):
    first_err = exc.errors()[0] if exc.errors() else {}
    field = " -> ".join(str(loc) for loc in first_err.get("loc", []))
    msg = first_err.get("msg", "Invalid input parameter.")
    return JSONResponse(
        status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
        content={
            "error_code": "VALIDATION_FAILED",
            "title": "Invalid Request Parameters",
            "message": f"Field '{field}': {msg}",
            "action": "Please check the required fields and submit valid data.",
            "details": exc.errors()
        }
    )


@app.exception_handler(Exception)
async def global_exception_handler(request: Request, exc: Exception):
    """Structured global error handler providing human-friendly messages."""
    logger.exception("Global exception caught on %s: %s", request.url, exc)
    try:
        import sentry_sdk
        if sentry_sdk.is_initialized():
            sentry_sdk.capture_exception(exc)
    except Exception:
        pass
    err_dict = translate_error_to_icare_response(exc)
    if isinstance(exc, (SystemError, MemoryError)):
        resp_status = status.HTTP_500_INTERNAL_SERVER_ERROR
    elif err_dict.get("error_code") == "DB_NETWORK_TIMEOUT":
        resp_status = status.HTTP_503_SERVICE_UNAVAILABLE
    else:
        resp_status = status.HTTP_400_BAD_REQUEST
    return JSONResponse(
        status_code=resp_status,
        content=err_dict
    )


# Include Routers
app.include_router(auth.router)
app.include_router(co_dashboard.router)
app.include_router(co_portfolio.router)
app.include_router(co_collections.router)
app.include_router(co_cashbook.router)
app.include_router(co_withdrawals.router)
app.include_router(co_origination.router)
app.include_router(bm_dashboard.router)
app.include_router(bm_cashbook.router)
app.include_router(bm_approvals.router)
app.include_router(bm_groups_members.router)
app.include_router(bm_stock_inventory.router)
app.include_router(am_dashboard.router)
app.include_router(admin_dashboard.router)
app.include_router(admin_system.router)
app.include_router(audit.router)
app.include_router(users.router)
app.include_router(hr.router)
app.include_router(reports.router)
app.include_router(onboarding.router)
app.include_router(telemetry.router)
app.include_router(transactions.router)
app.include_router(observability.router)
app.include_router(procurement.router)
app.include_router(bf_governance.router)
app.include_router(overdues.router)
app.include_router(finance.router)


@app.get("/health")
@app.get("/api/health")
@app.get("/api/health/liveness")
def health_check():
    """Fast process liveness check."""
    sentry_active = False
    try:
        import sentry_sdk
        sentry_active = bool(sentry_sdk.is_initialized())
    except Exception:
        pass
    return {
        "status": "healthy",
        "service": "ICARE Core Banking API",
        "version": "1.0.0",
        "apm_enabled": sentry_active
    }


@app.get("/api/health/ready")
def readiness_check():
    """
    Deep readiness check verifying database connectivity, roundtrip latency,
    and external service circuit breaker status.
    Fails closed with HTTP 503 if the database is unreachable or circuit is open.
    """
    import time
    from services.circuit_breaker import get_circuit_breaker, CircuitState
    from database.connection import get_supabase_client

    db_cb = get_circuit_breaker("database")
    cb_status = db_cb.get_status()

    if cb_status.get("state") == CircuitState.OPEN.value:
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={
                "status": "unhealthy",
                "service": "ICARE Core Banking API",
                "ready": False,
                "database": {"status": "circuit_open", "details": cb_status},
                "circuit_breaker": cb_status
            }
        )

    t0 = time.monotonic()
    try:
        # Lightweight database connectivity verification
        client = get_supabase_client()
        res = client.table("clients").select("client_id").limit(1).execute()
        latency_ms = round((time.monotonic() - t0) * 1000, 2)
        return {
            "status": "ready",
            "service": "ICARE Core Banking API",
            "version": "1.0.0",
            "ready": True,
            "database": {
                "status": "connected",
                "latency_ms": latency_ms
            },
            "circuit_breaker": cb_status
        }
    except Exception as ex:
        latency_ms = round((time.monotonic() - t0) * 1000, 2)
        return JSONResponse(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            content={
                "status": "unhealthy",
                "service": "ICARE Core Banking API",
                "ready": False,
                "database": {
                    "status": "disconnected",
                    "error": str(ex),
                    "latency_ms": latency_ms
                },
                "circuit_breaker": cb_status
            }
        )


import os
from starlette.staticfiles import StaticFiles

web_dir = os.path.join(os.path.dirname(os.path.dirname(__file__)), "frontend_flutter", "build", "web")
if os.path.exists(web_dir):
    app.mount("/", StaticFiles(directory=web_dir, html=True), name="static")

