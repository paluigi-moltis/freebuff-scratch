#!/usr/bin/env python3
"""Create the data used by test/rustfs_smoke_test.dart.

Requires boto3 and a running RustFS (or other S3-compatible) server.
Reads RUSTFS_ENDPOINT, RUSTFS_ACCESS_KEY, RUSTFS_SECRET_KEY and optional
RUSTFS_TEST_BUCKET (default: smoke-bucket) from the environment.

Usage:
    set -a; source .env; set +a
    python3 tool/seed_rustfs_smoke.py
"""

import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

try:
    import boto3
    from botocore.config import Config
    from botocore.exceptions import ClientError
except ImportError:
    sys.exit("boto3 is required: python3 -m pip install boto3")

FIXED_OBJECTS = {
    "readme.txt": b"hello from smoke test\n",
    "photos/a.jpg": bytes(range(1, 33)),
    "photos/weird name + plus.txt": b"weird + name\n",
    "photos/2024/x.png": b"\x89PNG fake",
    "docs/report.pdf": b"%PDF-1.4 fake",
    "archive.zip": b"PK\x03\x04 fake",
}
BULK_COUNT = 1100


def main() -> int:
    endpoint = os.environ.get("RUSTFS_ENDPOINT")
    access_key = os.environ.get("RUSTFS_ACCESS_KEY")
    secret_key = os.environ.get("RUSTFS_SECRET_KEY")
    if not (endpoint and access_key and secret_key):
        return print_and_fail(
            "Set RUSTFS_ENDPOINT, RUSTFS_ACCESS_KEY and RUSTFS_SECRET_KEY first."
        )
    bucket = os.environ.get("RUSTFS_TEST_BUCKET", "smoke-bucket")
    client = boto3.client(
        "s3",
        endpoint_url=endpoint,
        aws_access_key_id=access_key,
        aws_secret_access_key=secret_key,
        region_name="us-east-1",
        config=Config(s3={"addressing_style": "path"}),
    )
    try:
        client.create_bucket(Bucket=bucket)
    except ClientError as error:
        code = error.response.get("Error", {}).get("Code", "")
        if code not in ("BucketAlreadyOwnedByYou", "BucketAlreadyExists"):
            raise

    for key, body in FIXED_OBJECTS.items():
        client.put_object(Bucket=bucket, Key=key, Body=body)

    def put(index: int) -> None:
        key = f"bulk/item_{index:04d}.txt"
        client.put_object(Bucket=bucket, Key=key, Body=f"bulk item {index}\n".encode())

    started = time.time()
    with ThreadPoolExecutor(max_workers=24) as pool:
        list(pool.map(put, range(BULK_COUNT)))
    total = len(FIXED_OBJECTS) + BULK_COUNT
    print(
        f"Seeded bucket {bucket!r} with {total} objects "
        f"({BULK_COUNT} bulk uploads in {time.time() - started:.1f}s)."
    )
    return 0


def print_and_fail(message: str) -> int:
    print(message, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
