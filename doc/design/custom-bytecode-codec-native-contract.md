# Custom codec 原生契约（阶段 2）

状态：原生实现；Dart/Isolate 接入、真正的 codec/dispatch 夹具及平台运行矩阵仍按[落地计划](custom-bytecode-codec-implementation.md)推进。本契约绑定当前嵌入的 QuickJS 2026-06-04 内部结构，不承诺跨 QuickJS 版本的二进制兼容。

## 编译与头文件

沿用阶段 1 的 `FLUTTER_QJS_CUSTOM_CODEC_HEADER` 配置。未配置时，自定义字段、声明、调用/恢复/清理分派和尾部 include 均被预处理移除；擦除分配器可独立选择。

头文件只在 `quickjs.c` 尾部作为 C 源码包含，此时可访问本翻译单元已有的内部类型和 static helper。包含时定义 `QJS_CUSTOM_CODEC_IMPLEMENTATION=1`，之后取消定义。共享常量可以置于此条件之外，具体实现可以置于条件之内；FFI 不会包含宿主头文件。宿主必须定义以下三个 static 函数：

```c
static JSValue qjs_custom_read_module(JSContext *ctx, const uint8_t *buf,
                                     size_t len, int32_t flags);
static JSValue qjs_custom_call_internal(JSContext *caller_ctx,
                                       JSValueConst func_obj,
                                       JSValueConst this_obj,
                                       JSValueConst new_target,
                                       int argc, JSValue *argv, int flags);
static void qjs_custom_free_bytecode(JSRuntime *rt, JSFunctionBytecode *b);
```

宿主代码须兼容目标 C 编译器。MSVC 不支持 computed goto；自定义 dispatch 必须自行提供 switch 路径。这里不会改写或生成上游解释器。

## 模块读取与所有权

`qjs_custom_read_module` 接收借用的输入，只能在调用期间访问。若运行期仍需输入内容，须复制到自己拥有并会清理的存储；不能保留调用方 scratch 指针，不能将该指针交给 `JS_READ_OBJ_ROM_DATA` 后让其逃逸。

- `flags` 完整传给宿主，由宿主解释；核心不赋予其标准 QuickJS reader flags 的含义。
- 成功时返回一个拥有的 `JS_TAG_MODULE` 引用，模块已经归属当前 context 的注册表；不执行模块入口。
- 失败时返回 `JS_EXCEPTION` 并设置 context 异常。私有桥接层会拒绝非 module 返回值，并为没有异常的 `JS_EXCEPTION` 补上 InternalError。
- 私有桥接层在 `resolve != 0` 时调用 `JS_ResolveModule`，然后在成功和失败路径都释放读取器交出的额外引用。context 中的注册随 context 生命周期结束。
- 与现有 `jsReadModuleBytecode` 相同，resolve 失败不承诺事务回滚：之前注册的模块可能仍在当前 context 中；需要彻底清理时替换 context。
- 宿主负责检查容器、长度、索引、校验值及被支持的语言/指令范围。QuickJS 的普通 bytecode reader 不是不可信输入的验证器，本接口也不会把它变成验证器。

私有 C 链接函数 `qjs_custom_register_module` 由核心提供，供 FFI 调用；宿主不得重复定义它。它不属于动态导出的 FFI ABI。

## 函数字段、执行与清理

`custom_flags` 和 `custom_opaque` 放在 `JSFunctionBytecode.debug` **之前**。普通编译走 `js_mallocz`；反序列化的临时结构和目标分配也清零，并复制 debug 之前的字段。因此普通函数以及剥离 debug 的函数都以 `0` / `NULL` 初始化，不增加新的运行期初始化步骤。标准序列化不持久化自定义元数据。

宿主一旦把状态交给 bytecode，就必须在后续可能失败的操作前置非零 flags，保证错误清理能到达 hook。`custom_opaque` 用于原生元数据，不会被 GC 自动遍历；JS 引用必须放入核心已有且正确管理所有权的被追踪结构，例如 constant pool，不能仅藏在 opaque 中。

执行分派发生在核心入口中断检查之后：

- 普通 bytecode 函数：在获取 `b` 后、分配/安装本地栈帧之前分派。
- async/generator 恢复：从保存的 `frame.cur_func` 获取 `b` 后立即分派，此时 `cur_sp` 尚未清空，当前帧尚未安装到运行时。

恢复时 `func_obj` 是携带 `JSAsyncFunctionState *` 的非 object 标记值，应根据 `JS_CALL_FLAG_GENERATOR` 解码，不能当作普通函数对象。宿主负责完整的栈大小检查、realm、参数所有权（包括 `COPY_ARGV`）、frame 安装/恢复、throw_flag、局部引用关闭、挂起偏移、异常传播和清理；返回值遵守上游 `JS_CallInternal` 的拥有引用/异常/暂停协议。仅有入口检查不足以终止无限循环，宿主 dispatch 必须定期调用 `js_poll_interrupts`。

清理 hook 在上游扫描指令里的 atom、释放 constant pool、realm 和 debug 信息**之前**调用。宿主须释放自有资源并清空 flags/opaque；若改变了 `byte_code_buf` 的格式或所有权，须先恢复可供上游扫描的标准缓冲区，或自行释放对应 atom 并把缓冲区置空。宿主不得释放 `b`、重复释放上游拥有的字段，或依赖一个仍可执行 JS 的 context。不要把自定义编码缓冲区交给未经适配的标准 bytecode writer/debug helper。

## 导出的 FFI

```c
int32_t jsHasCustomCodec(void);
int32_t jsRegisterCustomModule(JSContext *ctx, const uint8_t *buf,
                                size_t len, int32_t flags, int32_t resolve);
JSRuntime *jsNewRuntimeEx(JSChannel channel, int64_t timeout,
                          int32_t scrub_memory_on_free);
void jsSecureZero(void *ptr, size_t len);
```

`jsHasCustomCodec` 报告本机库的编译能力（0/1），不需要 runtime。默认构建的注册接口返回 -1，留下 `TypeError: custom bytecode codec is not enabled in this build`。启用构建拒绝空/null 输入，注册和 resolve 全程置于现有可嵌套的超时窗口；返回 0 或 -1，后者须取出并释放异常。

旧 `jsNewRuntime` ABI 保留，并调用关闭擦除的路径；`jsNewRuntimeEx` 的非零选项选择擦除分配器及 owned-buffer finalizer。初始化失败返回 NULL。该阶段还没有 Dart 构造参数或 Dart 方法。

`jsSecureZero` 使用 volatile 字节写及 C++ 编译器栅栏，支持不对齐的区域和零长度；NULL 为 no-op。该实现避免引入 Android API 21 上不存在的额外 libc 符号。它不释放缓冲区；调用方仍需使用原分配器释放。

## 内存擦除边界

擦除分配器使用独立的、按 `max_align_t` 对齐的长度头，检查加法溢出，计入 `malloc_count` / `malloc_size` 和运行时内存限制。free 在交还系统前擦除长度头及请求的 payload；realloc 始终分配新块、复制保留区域、擦除并释放旧块，缩小同样处理，失败保持旧指针及内容不变。realloc 临时同时持有新旧块，限制按最终占用记账，不承诺约束此时的瞬时物理峰值。

QuickJS 2026 的小对象从 arena 分配，malloc 表收不到每次小对象释放通知。因此这里保证**底层块/arena 交还系统时**擦除；不保证每个小对象释放后立刻覆盖还留在 arena 内的旧字节。普通构建的上游分配器及解释器不会增加逐对象的擦除分支。

`jsNewArrayBufferOwned` / `jsNewTypedArrayOwned` 另外选择擦除 finalizer，保存原始长度，在释放、transfer、运行时销毁和封装失败时擦除所接管的原生缓冲区；该回调不依赖销毁时已移除的 `RuntimeOpaque`。传入这些接口本身即转移所有权，长度必须对应调用方实际分配的区域。

边界不包括 Dart 堆、C++ JSValue 盒子、调用方尚未转移的内存、外部 ArrayBuffer、自定义共享存储、栈、操作系统副本或其他宿主副本。后续 Dart scratch 会显式调用 `jsSecureZero`，不能依赖运行时分配器代替。

## 验证夹具与范围

`example/test/fixtures/build_codec_header.h` 使用测试容器 `QJSP + uint16-le 名称长度 + 名称 + UTF-8 源码`。它编译普通模块，标记函数并分配 opaque，以便验证普通调用、恢复和清理 hook；hook 临时清除 flags 并委托上游解释器。它不实现自定义 bytecode，不证明自定义 opcode、dispatch 或异常栈布局正确，不能用于生产容器或作为安全验证器。

`scripts/check-codec-build.py` 在默认/启用、Debug/Release 配置中运行 `example/test/native/` 两个原生测试，并检查动态导出。allocator 测试通过链接器包装在真正的 free 之前检查字节，不读取已经释放的内存，也强制制造 ArrayBuffer / TypedArray 封装失败。
