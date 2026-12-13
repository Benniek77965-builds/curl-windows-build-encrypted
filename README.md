# curl-x86-builder | Encrypted Windows x86 builds

此仓库由 curl 密文云编译启动器管理。只有引导脚本、工作流、属性、说明和加密的 payload.bin 会自动提交。不要向这里提交源码、密钥或其他文件。请仅授予可信成员写权限。

在本机双击 build-curl-windows-cloud.bat 提交任务并取回结果。也可在 Actions 的 build-windows 页面选择 main，手动运行时将 request_id 和 payload_sha256 留空。使用原密钥在本机运行 download-curl-windows-cloud.bat -RunId 运行编号，即可下载并解密成品或失败日志。

公开仓库的工作流、任务参数、状态、时间和文件大小等信息仍可见。云端编译时会在运行器上解密文件。
