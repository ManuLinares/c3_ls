module analyzer::core::arch;

import analyzer::core;
import analyzer::core::os;

<*
 Features c3c sets itself, which `$featdef` cannot redeclare, and when c3c sets them.
*>
enum BuiltinFeature : char (String name, String doc)
{
	AARCH64            { "AARCH64", "Set for AArch64 targets." },
	ANDROID            { "ANDROID", "Set for Android targets when linking libc (`--link-libc=yes`)." },
	ARCH_128_BIT       { "ARCH_128_BIT", "Set when the target's registers are 128 bits wide." },
	ARCH_16_BIT        { "ARCH_16_BIT", "Set when the target's registers are 16 bits wide." },
	ARCH_32_BIT        { "ARCH_32_BIT", "Set when the target's registers are 32 bits wide." },
	ARCH_64_BIT        { "ARCH_64_BIT", "Set when the target's registers are 64 bits wide." },
	ARCH_8_BIT         { "ARCH_8_BIT", "Set when the target's registers are 8 bits wide." },
	ARM                { "ARM", "Set for ARM targets." },
	ARMB               { "ARMB", "Set for big-endian ARM targets." },
	ASAN               { "ASAN", "Set with `--sanitize=address`." },
	BACKTRACE          { "BACKTRACE", "Set when backtraces are shown: by default, unless `-Oz` or `--show-backtrace=no`." },
	BENCHMARKING       { "BENCHMARKING", "Set when building benchmarks: `c3c benchmark`, `c3c compile-benchmark` or `--benchmarking`." },
	BIG_ENDIAN         { "BIG_ENDIAN", "Set for big-endian targets." },
	BSD                { "BSD", "Set for FreeBSD, NetBSD and OpenBSD targets when linking libc (`--link-libc=yes`)." },
	CUSTOM_LIBC        { "CUSTOM_LIBC", "Set with `--custom-libc=yes`." },
	DARWIN             { "DARWIN", "Set for macOS, iOS, tvOS and watchOS targets when linking libc (`--link-libc=yes`)." },
	DEBUG_SYMBOLS      { "DEBUG_SYMBOLS", "Set when full debug info is emitted: by default, unless `-Os`, `-Oz`, `-g0` or `-gline-tables-only`; `-g` forces it." },
	EMSCRIPTEN         { "EMSCRIPTEN", "Set for Emscripten targets when linking libc (`--link-libc=yes`)." },
	FREEBSD            { "FREEBSD", "Set for FreeBSD targets when linking libc (`--link-libc=yes`)." },
	FREESTANDING       { "FREESTANDING", "Set when linking neither libc nor a custom libc: `--link-libc=no`, the default for bare ELF and WebAssembly targets." },
	FREESTANDING_ELF   { "FREESTANDING_ELF", "Set without libc for targets other than Windows, macOS and WebAssembly." },
	FREESTANDING_MACHO { "FREESTANDING_MACHO", "Set without libc for macOS targets." },
	FREESTANDING_PE32  { "FREESTANDING_PE32", "Set without libc for Windows targets." },
	FREESTANDING_WASM  { "FREESTANDING_WASM", "Set without libc for WebAssembly targets." },
	IOS                { "IOS", "Set for iOS targets when linking libc (`--link-libc=yes`)." },
	LIBC               { "LIBC", "Set when linking libc: `--link-libc=yes`, the default for targets with an OS." },
	LINUX              { "LINUX", "Set for Linux targets when linking libc (`--link-libc=yes`)." },
	LITTLE_ENDIAN      { "LITTLE_ENDIAN", "Set for little-endian targets." },
	MACOS              { "MACOS", "Set for macOS targets when linking libc (`--link-libc=yes`)." },
	MSAN               { "MSAN", "Set with `--sanitize=memory`." },
	NATIVE_F128        { "NATIVE_F128", "Set when the target supports `float128` natively." },
	NATIVE_F16         { "NATIVE_F16", "Set when the target supports `float16` natively." },
	NATIVE_I128        { "NATIVE_I128", "Set when the target supports `int128` natively." },
	NETBSD             { "NETBSD", "Set for NetBSD targets when linking libc (`--link-libc=yes`)." },
	NO_LIBC            { "NO_LIBC", "Set when linking neither libc nor a custom libc: `--link-libc=no`, the default for bare ELF and WebAssembly targets." },
	OPENBSD            { "OPENBSD", "Set for OpenBSD targets when linking libc (`--link-libc=yes`)." },
	POSIX              { "POSIX", "Set for Linux, Android, BSD, Darwin and Emscripten targets when linking libc (`--link-libc=yes`)." },
	PRINT_PANIC        { "PRINT_PANIC", "Set unless both panic messages and backtraces are off. Panic messages are off at `-O4`, `-O5`, `-Os`, `-Oz` or with `--panic-msg=no`; backtraces at `-Oz` or with `--show-backtrace=no`." },
	RISCV32            { "RISCV32", "Set for 32-bit RISC-V targets." },
	RISCV64            { "RISCV64", "Set for 64-bit RISC-V targets." },
	SAFE_MODE          { "SAFE_MODE", "Set when safety checks are on: at `-O0` and `-O1`, or with `--safe=yes`." },
	TESTING            { "TESTING", "Set when building tests: `c3c test`, `c3c compile-test` or `--testing`." },
	TSAN               { "TSAN", "Set with `--sanitize=thread`." },
	TVOS               { "TVOS", "Set for tvOS targets when linking libc (`--link-libc=yes`)." },
	WASI               { "WASI", "Set for WASI targets when linking libc (`--link-libc=yes`)." },
	WASM               { "WASM", "Set for WebAssembly targets." },
	WASM32             { "WASM32", "Set for 32-bit WebAssembly targets." },
	WASM64             { "WASM64", "Set for 64-bit WebAssembly targets." },
	WATCHOS            { "WATCHOS", "Set for watchOS targets when linking libc (`--link-libc=yes`)." },
	WIN32              { "WIN32", "Set for Windows targets when linking libc (`--link-libc=yes`)." },
	X86                { "X86", "Set for 32-bit x86 targets." },
	X86_64             { "X86_64", "Set for x86-64 targets." },
	XTENSA             { "XTENSA", "Set for Xtensa targets." },
}

fn ArchType current()
{
	return env::ARCH_TYPE;
}

<*
 get the size of a pointer in bytes for the given architecture
*>
fn char ptr_size(ArchType arch)
{
	switch (arch)
	{
		case X86_64:
		case AARCH64:
		case RISCV64:
		case WASM64:
			return 8;
		case X86:
		case ARM:
		case WASM32:
			return 4;
		default:
			return 0;
	}
}

struct TargetFeatures
{
	OsType os;
	ArchType arch;
	String[] features;
}

<*
 Features c3c 0.8 enables in a default build of each of its targets that
 builds with the stdlib, as `$feat` reports them; one entry per OS and
 architecture.
*>
const TargetFeatures[*] C3C_TARGETS = {
	{ ANDROID, AARCH64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "ANDROID", "AARCH64" } },
	{ ANDROID, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "ANDROID", "X86_64" } },
	{ NONE, AARCH64, { "NO_LIBC", "FREESTANDING", "FREESTANDING_ELF", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "AARCH64" } },
	{ NONE, RISCV32, { "NO_LIBC", "FREESTANDING", "FREESTANDING_ELF", "BACKTRACE", "PRINT_PANIC", "NATIVE_F128", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "RISCV32" } },
	{ NONE, RISCV64, { "NO_LIBC", "FREESTANDING", "FREESTANDING_ELF", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F128", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "RISCV64" } },
	{ NONE, X86, { "NO_LIBC", "FREESTANDING", "FREESTANDING_ELF", "BACKTRACE", "PRINT_PANIC", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "X86" } },
	{ NONE, X86_64, { "NO_LIBC", "FREESTANDING", "FREESTANDING_ELF", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "X86_64" } },
	{ FREEBSD, X86, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "FREEBSD", "X86" } },
	{ FREEBSD, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "FREEBSD", "X86_64" } },
	{ IOS, AARCH64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "DARWIN", "IOS", "AARCH64" } },
	{ IOS, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "DARWIN", "IOS", "X86_64" } },
	{ LINUX, AARCH64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "LINUX", "AARCH64" } },
	{ LINUX, RISCV32, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_F128", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "LINUX", "RISCV32" } },
	{ LINUX, RISCV64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F128", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "LINUX", "RISCV64" } },
	{ LINUX, X86, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "LINUX", "X86" } },
	{ LINUX, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "LINUX", "X86_64" } },
	{ MACOS, AARCH64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "DARWIN", "MACOS", "AARCH64" } },
	{ MACOS, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "DARWIN", "MACOS", "X86_64" } },
	{ WIN32, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "WIN32", "X86_64" } },
	{ NETBSD, AARCH64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "NETBSD", "AARCH64" } },
	{ NETBSD, X86, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "NETBSD", "X86" } },
	{ NETBSD, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "NETBSD", "X86_64" } },
	{ OPENBSD, X86, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "OPENBSD", "X86" } },
	{ OPENBSD, X86_64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "BSD", "OPENBSD", "X86_64" } },
	{ UNKNOWN, WASM32, { "NO_LIBC", "FREESTANDING", "FREESTANDING_WASM", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "WASM", "WASM32" } },
	{ UNKNOWN, WASM64, { "NO_LIBC", "FREESTANDING", "FREESTANDING_WASM", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "WASM", "WASM64" } },
	{ EMSCRIPTEN, WASM32, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "ARCH_32_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "POSIX", "EMSCRIPTEN", "WASM", "WASM32" } },
	{ WIN32, AARCH64, { "LIBC", "BACKTRACE", "PRINT_PANIC", "NATIVE_I128", "NATIVE_F16", "ARCH_64_BIT", "LITTLE_ENDIAN", "SAFE_MODE", "DEBUG_SYMBOLS", "WIN32", "AARCH64" } },
};

<*
 Features c3c enables for a default build for `target`; none for a target c3c lacks.
*>
fn String[] features(Allocator allocator, Target target)
{
	foreach (t : C3C_TARGETS)
	{
		if (t.os == target.os && t.arch == target.arch) return alloc::clone_slice(allocator, t.features);
	}
	return {};
}

fn TargetLayout get_platform_layout(OsType os, ArchType arch)
{
	TargetLayout layout;
	for (char i = BitSizes.BITS8.ordinal; i < BitSizes::len; i++)
	{
		AlignData align = os::get_alignment(os, arch, BitSizes::from_ordinal(i).bits);
		layout.integers[i] = align;
		layout.floats[i] = align;
	}
	layout.integers[BitSizes.BIT1] = layout.integers[BitSizes.BITS8];
	layout.floats[BitSizes.BIT1] = layout.floats[BitSizes.BITS8];
	return layout;
}

fn void test_bitsizes() @test
{
	// Test X86_64 Linux (Standard 64-bit ABI)
	TargetLayout layout = get_platform_layout(LINUX, X86_64);

	test::eq(layout.integers[BitSizes.BITS64].align, 8u);
	test::eq(layout.integers[BitSizes.BITS64].pref_align, 8u);
	test::eq(layout.integers[BitSizes.BITS32].align, 4u);
	test::eq(layout.integers[BitSizes.BITS128].align, 16u);
	test::eq(layout.integers[BitSizes.BITS8].align, 1u);
	test::eq(layout.integers[BitSizes.BIT1].align, 1u);
}
