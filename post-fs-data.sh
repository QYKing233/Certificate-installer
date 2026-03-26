#!/system/bin/sh

# 将脚本后续的所有标准输出（stdout）重定向到日志文件
exec > /data/local/tmp/CustomCACert.log
# 将标准错误（stderr）也重定向到标准输出，即同样记录到日志中
exec 2>&1

# 开启调试模式，执行每条命令前先打印该命令及其参数
set -x

# 获取脚本所在的目录路径
MODDIR=${0%/*}

# 定义一个函数，用于同步 SELinux 上下文（权限标签）
set_context() {
    # 如果系统当前不是 SELinux 强制（Enforcing）模式，则直接跳过，无需处理
    [ "$(getenforce)" = "Enforcing" ] || return 0

    # 定义一个默认的 SELinux 标签
    default_selinux_context=u:object_r:system_file:s0
    # 从参考路径（参数1）中获取其现有的 SELinux 标签
    selinux_context=$(ls -Zd $1 | awk '{print $1}')

    # 如果获取到了标签且不是无效值 "?"
    if [ -n "$selinux_context" ] && [ "$selinux_context" != "?" ]; then
        # 将该标签递归应用到目标路径（参数2）
        chcon -R $selinux_context $2
    else
        # 否则使用默认标签进行递归修复
        chcon -R $default_selinux_context $2
    fi
}

# 递归修改模块目录下 CA 证书文件夹的所有者为 root:root (0:0)
chown -R 0:0 ${MODDIR}/system/etc/security/cacerts
# 根据系统原始证书目录，修复模块目录下证书文件的 SELinux 标签
set_context /system/etc/security/cacerts ${MODDIR}/system/etc/security/cacerts

# Android 14 支持处理
# 由于 Android 14 引入了 APEX 机制，Magisk 无法直接通过 overlay 方式修改 /apex 路径，
# 因此这里采用了手动挂载（Non-Magisk way）的方法。
if [ -d /apex/com.android.conscrypt/cacerts ]; then
    # 准备工作：清除并重新创建一个临时目录作为中转
    rm -f /data/local/tmp/sys-ca-copy
    mkdir -p /data/local/tmp/sys-ca-copy
    # 在临时目录下挂载一个 tmpfs（内存文件系统），防止产生冗余实体文件
    mount -t tmpfs tmpfs /data/local/tmp/sys-ca-copy
    # 将系统 APEX 内部原始的所有 CA 证书复制到这个内存临时目录中
    cp -f /apex/com.android.conscrypt/cacerts/* /data/local/tmp/sys-ca-copy/

    # 将模块中自定义的证书也复制进去（由于是覆盖复制，同名文件将被模块版替换）
    cp -f ${MODDIR}/system/etc/security/cacerts/* /data/local/tmp/sys-ca-copy
    # 设置内存目录的所有者为 root
    chown -R 0:0 /data/local/tmp/sys-ca-copy
    # 仿照原始 APEX 证书目录修复内存目录的 SELinux 标签
    set_context /apex/com.android.conscrypt/cacerts /data/local/tmp/sys-ca-copy

    # 统计合并后的证书数量
    CERTS_NUM="$(ls -1 /data/local/tmp/sys-ca-copy | wc -l)"
    # 安全检查：如果证书总数大于 10 个（防止空挂载导致系统应用证书报错）
    if [ "$CERTS_NUM" -gt 10 ]; then
        # 在当前命名空间执行绑定挂载（bind mount），使系统识别到合并后的证书
        mount --bind /data/local/tmp/sys-ca-copy /apex/com.android.conscrypt/cacerts
        # 遍历关键系统进程（init 和 zygote 进程族），并进入它们的 Mount Namespace 注入挂载
        # 这是为了确保所有 App 进程都能看到挂载后的证书目录
        for pid in 1 $(pgrep zygote) $(pgrep zygote64); do
            nsenter --mount=/proc/${pid}/ns/mnt -- \
                mount --bind /data/local/tmp/sys-ca-copy /apex/com.android.conscrypt/cacerts
        done
    else
        # 如果证书数量异常（通常是复制失败），出于系统安全考虑放弃操作
        echo "Cancelling replacing CA storage due to safety"
    fi
    # 卸载挂载的临时源（由于已执行了多次 bind mount，卸载源目录不会影响已经建立的挂载链）
    umount /data/local/tmp/sys-ca-copy
    # 删除临时目录
    rmdir /data/local/tmp/sys-ca-copy
fi