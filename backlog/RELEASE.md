# Як перевіряти й релізити

## Перевірка

- `xcodegen generate && xcodebuild test -project PhotoSwipe.xcodeproj -scheme PhotoSwipe -destination 'platform=macOS'`

## Реліз

- Push у `main`. Pre-push hook запускає `scripts/install.sh`: він закриває запущений PhotoSwipe і ставить нову збірку з робочої копії.
- Коміт, що змінює лише `backlog/`, пушити з `--no-verify`.

## Після релізу

- Відкрити PhotoSwipe з `/Applications` і перевірити зміну.
