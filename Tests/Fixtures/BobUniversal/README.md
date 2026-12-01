# Universal 1.0.0 compatibility fixture

`universal-1.0.0.bobplugin` is the unmodified Universal plugin release by Vincent Young (MIT). Its four ZIP members match `src/` at commit `740e43bd8b52196b55bcca7b78ee8f1224b5a0c1` byte for byte. The archive’s SHA-256 is `55aa3116bbad9b37a9827cbef28beab354bd6454e45a375326532eaa99276d18`. The MIT license is included alongside the archive. [Upstream release](https://github.com/missuo/bob-plugin-universal/releases/tag/v1.0.0)

The test imports the archive, replaces its default service URL with `https://fixture.invalid`, and routes every request through a local URLProtocol fixture. It exercises the released plugin’s CommonJS language table, `$option`, UTF-8 `$data`, Promise-based `$http` and completion handling. This archive is a test input and is excluded from the packaged application.
