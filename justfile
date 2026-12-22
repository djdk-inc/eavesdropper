setup:
    git config user.name djdk-inc
    git config user.email 5825474+djdk-inc@users.noreply.github.com
    git remote set-head origin --auto
    git config core.hooksPath .githooks
    uv sync --frozen
