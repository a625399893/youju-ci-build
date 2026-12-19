"""假的 OpenAI 兼容端点，只用来验证 llm.py 的校验逻辑。

故意返回三种坏数据，看代码能不能全部挡住：
   1. 真 quote（原文有）
   2. 编造的 quote（原文没有）
   3. 归属反了（本人说的话记成对方）
   4. 模糊承诺（"尽快"，不该算）

用法：
    python3 tests/fake_llm.py 8799
然后让服务指向它：
    YJ_LLM_BASE=http://127.0.0.1:8799/v1 YJ_LLM_KEY=x YJ_LLM_MODEL=fake
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

MODE = {"bad": True, "boom": False}

ANSWER_BAD = [
    {"key": "admitAmount", "start": 35.0, "quote": "这个钱我们确实还欠着一共是八千三"},
    {"key": "admitPeriod", "start": 47.0, "quote": "欠你的我认，一万二"},
    {"key": "promisePay", "start": 65.0, "quote": "尽快给你处理"},
    {"key": "admitAmount", "start": 10.0, "quote": "我这边也等着用钱"},
]

ANSWER_CLEAN = [
    {"key": "admitAmount", "start": 35.0, "quote": "这个钱我们确实还欠着一共是八千三"},
    {"key": "admitPeriod", "start": 47.0, "quote": "从八月到十一月四个月没给你"},
    {"key": "promisePay", "start": 65.0, "quote": "月底之前十二月三十一号前给你打过去"},
    {"key": "refuseWritten", "start": 79.0, "quote": "书面就不用了吧我说了还不算数吗"},
]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        body = json.loads(self.rfile.read(length) or b"{}")
        if MODE["boom"]:
            self.send_response(500)
            self.end_headers()
            self.wfile.write(b"boom")
            return

        content = json.dumps(ANSWER_BAD if MODE["bad"] else ANSWER_CLEAN, ensure_ascii=False)
        payload = {"choices": [{"message": {"role": "assistant", "content": content}}]}
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8799
    if len(sys.argv) > 2:
        MODE["bad"] = sys.argv[2] != "clean"
        MODE["boom"] = sys.argv[2] == "boom"
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
