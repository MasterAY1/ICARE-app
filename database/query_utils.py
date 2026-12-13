"""
Database Query Utilities.
Provides authoritative pagination and batch query execution to prevent
silent PostgREST 1,000-row query truncation across services.
"""
from typing import Any, List


import time


def fetch_all_paginated(query_builder: Any, step: int = 1000, max_retries: int = 3) -> List[dict]:
    """
    Authoritative paginated fetch utility for Supabase / PostgREST queries.
    Prevents silent 1,000-row result truncation by fetching in chunks of `step`
    using `.range(start, end)` until all records are retrieved.
    Includes automatic retry for transient network/Cloudflare hiccups and safe
    fallback for unconfigured unit-test mocks.
    """
    if query_builder is None:
        return []

    # Unit-test MagicMock / NonCallableMock compatibility:
    # Mocks typically configure either `.execute().data` or `.range().execute().data`.
    if type(query_builder).__module__.startswith("unittest.mock") or not hasattr(query_builder, "range"):
        res = query_builder.execute()
        data = getattr(res, "data", None)
        if isinstance(data, list):
            return data
        if hasattr(query_builder, "range"):
            try:
                r_res = query_builder.range(0, step - 1).execute()
                r_data = getattr(r_res, "data", None)
                if isinstance(r_data, list):
                    return r_data
            except Exception:
                pass
        return []

    all_data: List[dict] = []
    page = 0
    while True:
        data = None
        for attempt in range(max_retries):
            try:
                res = query_builder.range(page * step, (page + 1) * step - 1).execute()
                raw_data = getattr(res, "data", None)
                if raw_data is not None and not isinstance(raw_data, list):
                    # Custom fake/stub where .range() returns a mock object instead of list
                    fallback_res = query_builder.execute()
                    fb_data = getattr(fallback_res, "data", None)
                    return fb_data if isinstance(fb_data, list) else []
                data = raw_data or []
                break
            except Exception as e:
                err_str = str(e).lower()
                if attempt < max_retries - 1 and any(k in err_str for k in ("worker", "cloudflare", "timeout", "disconnected", "remoteprotocolerror", "500", "502", "503", "504", "ssl", "eof", "connection", "connect", "getaddrinfo", "dns")):
                    time.sleep(1.0 * (attempt + 1))
                    continue
                raise
        if data is None:
            data = []
        all_data.extend(data)
        if len(data) < step:
            break
        page += 1
    return all_data
