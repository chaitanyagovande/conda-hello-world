"""
Conda Hello World — a simple Flask app that exercises every dependency
in environment.yml so we can demonstrate vulnerability scanning and
license auditing through JFrog Xray.
"""

import io
import json
import hashlib
from importlib.metadata import distributions

import numpy as np
import yaml
import requests
from flask import Flask, jsonify
from PIL import Image
from cryptography.fernet import Fernet

from app import __version__

app = Flask(__name__)


CONFIG = yaml.safe_load("""
app:
  name: conda-hello-world
  description: Deliberately-vulnerable demo for JFrog Xray scanning
""")


@app.route("/")
def index():
    return jsonify({
        "app": CONFIG["app"]["name"],
        "version": __version__,
        "description": CONFIG["app"]["description"],
    })


@app.route("/health")
def health():
    return jsonify({"status": "ok"})


@app.route("/demo/numpy")
def demo_numpy():
    matrix = np.random.rand(3, 3)
    eigenvalues = np.linalg.eigvals(matrix)
    return jsonify({
        "library": "numpy",
        "operation": "eigenvalue decomposition of a random 3×3 matrix",
        "eigenvalues": eigenvalues.tolist(),
    })


@app.route("/demo/crypto")
def demo_crypto():
    key = Fernet.generate_key()
    fernet = Fernet(key)
    message = b"Hello from conda-hello-world"
    token = fernet.encrypt(message)
    return jsonify({
        "library": "cryptography",
        "operation": "Fernet symmetric encryption round-trip",
        "original": message.decode(),
        "encrypted_preview": token[:40].decode(),
        "decrypted": fernet.decrypt(token).decode(),
    })


@app.route("/demo/pillow")
def demo_pillow():
    img = Image.new("RGB", (64, 64), color=(42, 170, 226))
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    digest = hashlib.sha256(buf.getvalue()).hexdigest()
    return jsonify({
        "library": "Pillow",
        "operation": "generate a 64×64 solid-colour PNG",
        "sha256": digest,
        "size_bytes": buf.tell(),
    })


@app.route("/demo/requests")
def demo_requests():
    resp = requests.get("https://httpbin.org/get", timeout=5)
    return jsonify({
        "library": "requests",
        "operation": "GET https://httpbin.org/get",
        "status_code": resp.status_code,
        "origin": resp.json().get("origin"),
    })


@app.route("/packages")
def packages():
    """List installed packages, their versions, and licenses."""
    pkgs = []
    for dist in sorted(distributions(), key=lambda d: d.metadata["Name"].lower()):
        pkgs.append({
            "name": dist.metadata["Name"],
            "version": dist.metadata["Version"],
            "license": dist.metadata.get("License") or "Unknown",
        })
    return jsonify(pkgs)


def main():
    app.run(host="0.0.0.0", port=5000, debug=True)


if __name__ == "__main__":
    main()
