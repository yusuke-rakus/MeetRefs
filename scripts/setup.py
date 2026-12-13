"""Prepare models after mise has installed project dependencies."""

from .models import prepare_models

if __name__ == "__main__":
    try:
        prepare_models()
    except RuntimeError as exc:
        raise SystemExit(str(exc)) from exc
    print("モデルの準備が完了しました。mise run doctor で接続を確認できます。")
