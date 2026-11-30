"""Regression test: real weights, CPU inference, French chat; no mocked answers."""
import hashlib
import pathlib
import re
import subprocess
import sys
import tempfile
from llama_cpp import Llama

ROOT = pathlib.Path(__file__).resolve().parents[2]
source = (ROOT / "SarahIA/SarahIA/Services/AIService.swift").read_text()
policy = re.search(r'static let systemPrompt = "([^"]+)"', source).group(1)
chat = source.split("// Only genuine generative inference for conversation", 1)[1].split("public func generateLocalAssistantResponse", 1)[0]
assert "generateLocalAssistantResponse" in chat
assert "LocalNeuralIntelligenceEngine" not in chat
assert "generateSyncResponse" not in chat
repo = "https://github.com/200012Yoel/Sarah-Engine-pack/releases/download/ios-models-v0.1.1-46474537005-1/"
models = {
    "lite": ("qwen2.5-0.5b-instruct-q4_k_m.gguf", 491400032, "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db"),
    "standard": ("qwen2.5-1.5b-instruct-q4_k_m.gguf", 1117320736, "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e"),
}
name, size, expected = models[sys.argv[1]]
with tempfile.TemporaryDirectory() as work:
    model = pathlib.Path(work) / name
    subprocess.run(["curl", "-fL", "--retry", "3", "--connect-timeout", "20", "-o", str(model), repo + name], check=True)
    assert model.stat().st_size == size, "Incorrect model size"
    with model.open("rb") as file:
        assert file.read(4) == b"GGUF"
        file.seek(0)
        assert hashlib.file_digest(file, "sha256").hexdigest() == expected
    llm = Llama(model_path=str(model), n_ctx=2048, n_threads=2, n_gpu_layers=0, verbose=False)
    cases = [
        ("Bonjour Sarah, comment vas-tu ?", None),
        ("Quelle est la capitale de la France ? Réponds en une phrase.", "paris"),
        ("De quelle couleur est habituellement le ciel par temps clair ?", "bleu"),
        ("Pourquoi mon application ne fonctionne pas ? Ne donne pas de code.", None),
    ]
    for question, word in cases:
        prompt = "<|im_start|>system\n" + policy + "<|im_end|>\n<|im_start|>user\nMESSAGE ACTUEL :\n" + question + "<|im_end|>\n<|im_start|>assistant\n"
        response = llm(prompt, max_tokens=192, temperature=0.2, top_p=0.9, top_k=40, stop=["<|im_end|>", "<|im_start|>"], echo=False)["choices"][0]["text"].strip()
        print(f"QUESTION: {question}\nANSWER: {response}", flush=True)
        assert len(response) > 3, "Empty response"
        assert not any(x in response.lower() for x in (chr(96)*3, "<!doctype", "<html", "<|im_", "<think>")), "Unexpected code/control tags"
        assert not response.lower().startswith(("def ", "func ", "import ", "class ")), "Unexpected code"
        if word:
            assert word in response.lower(), f"Expected {word}"
    print("Real model regression passed", flush=True)
