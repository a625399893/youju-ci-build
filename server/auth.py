"""鉴权与限流。

规则很简单，但要挡住两件事：ASR 额度被人白嫖、单 IP 把服务打挂。

    YJ_API_KEY 设了       → 所有 /v1/* 都要带 Authorization: Bearer <key>
    YJ_API_KEY 没设       → 只放行本机回环（127.0.0.1 / ::1 / localhost），
                            外部一律 403。本机联调不用配，扔公网立刻拒绝。
"""

import os
import time
from collections import defaultdict

from fastapi import HTTPException, Request

LOOPBACKS = {"127.0.0.1", "::1", "localhost", "testclient"}

# 每 IP 每分钟的上传发起次数；读接口不设限
# 一次导入最少要两次（init + commit），分了片还是两次 —— 但用户失败后是会连着点重试的。
# 6 次/分钟意味着「试到第三回就被关在门外」，而这时他正好最需要它成功。
UPLOAD_LIMIT = int(os.environ.get("YJ_UPLOAD_PER_MIN", "30"))
WINDOW = 60.0

_hits = defaultdict(list)


def client_ip(request):
    forwarded = request.headers.get("x-forwarded-for")
    if forwarded:
        return forwarded.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def require_key(request: Request):
    """放在每个 /v1 接口的 dependencies 里。"""
    expected = os.environ.get("YJ_API_KEY")

    if expected:
        header = request.headers.get("authorization") or ""
        token = header[7:].strip() if header.lower().startswith("bearer ") else request.headers.get("x-api-key", "")
        if not token:
            raise HTTPException(401, "缺少 Authorization: Bearer <key>")
        if token != expected:
            raise HTTPException(401, "key 不对")
        return

    # 没配 key 时，绝不能让公网裸奔
    if client_ip(request) not in LOOPBACKS:
        raise HTTPException(403, "服务未配置 YJ_API_KEY，只允许本机访问")


def throttle(request: Request):
    """只管发起转写的接口，防单 IP 刷额度。"""
    ip = client_ip(request)
    now = time.time()
    bucket = [t for t in _hits[ip] if now - t < WINDOW]
    if len(bucket) >= UPLOAD_LIMIT:
        wait = int(WINDOW - (now - bucket[0])) + 1
        raise HTTPException(429, "太快了，%d 秒后再试" % wait)
    bucket.append(now)
    _hits[ip] = bucket
