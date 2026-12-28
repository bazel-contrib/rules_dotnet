"""
Rule for compiling and running test binaries.

This rule can be used to compile and run any C# binary and run it as
a Bazel test.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "//dotnet/private:common.bzl",
    "default_csharp_lang_version",
    "get_compiler_wrapper",
    "get_csharp_compiler_worker",
    "get_toolchain",
    "is_debug",
    "resolve_enable_net_analyzers",
    "resolve_enforce_code_style_in_build",
)
load("//dotnet/private/rules/common:attrs.bzl", "CSHARP_BINARY_COMMON_ATTRS")
load("//dotnet/private/rules/common:binary.bzl", "BINARY_OUTPUT_GROUPS_DOC", "build_binary")
load("//dotnet/private/rules/common:resx.bzl", "split_resources")
load("//dotnet/private/rules/content_files:content_files.bzl", "resolve_content_file_mappings")
load("//dotnet/private/rules/csharp/actions:csharp_assembly.bzl", "AssemblyAction")
load("//dotnet/private/sdk:packs.bzl", "resolve_framework_references")
load("//dotnet/private/transitions:tfm_transition.bzl", "target_rid_initializer", "tfm_transition")

def _compile_action(ctx, tfm, toolchain):
    resources = split_resources(ctx)
    return AssemblyAction(
        ctx.actions,
        get_compiler_wrapper(ctx, toolchain),
        compiler_worker = get_csharp_compiler_worker(ctx),
        label = ctx.label,
        additionalfiles = ctx.files.additionalfiles,
        debug = is_debug(ctx),
        embed_sources = ctx.attr.embed_sources,
        defines = ctx.attr.defines,
        deps = ctx.attr.deps,
        exports = [],
        targeting_pack = ctx.attr._targeting_pack[0],
        internals_visible_to = ctx.attr.internals_visible_to,
        keyfile = ctx.file.keyfile,
        langversion = ctx.attr.langversion if ctx.attr.langversion != "" else default_csharp_lang_version(tfm, toolchain.dotnetinfo.csharp_default_version),
        resources = resources.files,
        resx = resources.resx,
        srcs = ctx.files.srcs,
        data = ctx.files.data,
        appsetting_files = ctx.files.appsetting_files,
        content_file_mappings = resolve_content_file_mappings(ctx.attr.content_files, ctx.label),
        compile_data = ctx.files.compile_data,
        out = ctx.attr.out,
        target = "exe",
        target_name = ctx.attr.name,
        target_framework = tfm,
        version = ctx.attr.version,
        user_secrets_id = ctx.attr.user_secrets_id,
        toolchain = toolchain,
        strict_deps = toolchain.strict_deps[BuildSettingInfo].value,
        generate_documentation_file = ctx.attr.generate_documentation_file,
        include_host_model_dll = False,
        include_msbuild_dlls = False,
        treat_warnings_as_errors = ctx.attr.treat_warnings_as_errors,
        warnings_as_errors = ctx.attr.warnings_as_errors,
        warnings_not_as_errors = ctx.attr.warnings_not_as_errors,
        warning_level = ctx.attr.warning_level,
        nowarn = ctx.attr.nowarn,
        project_sdk = ctx.attr.project_sdk,
        frameworks = resolve_framework_references(ctx.attr.project_sdk, getattr(ctx.attr, "framework_references", [])),
        root_namespace = ctx.attr.root_namespace,
        scoped_css_tool = ctx.attr._scoped_css_tool,
        xaml_tool = ctx.attr._xaml_tool,
        wpf_resources = ctx.files.wpf_resources,
        allow_unsafe_blocks = ctx.attr.allow_unsafe_blocks,
        nullable = ctx.attr.nullable,
        implicit_usings = ctx.attr.implicit_usings,
        global_usings = ctx.attr.global_usings,
        excluded_global_usings = ctx.attr.excluded_global_usings,
        run_analyzers = ctx.attr.run_analyzers,
        enable_net_analyzers = resolve_enable_net_analyzers(ctx),
        enforce_code_style_in_build = resolve_enforce_code_style_in_build(ctx),
        analysis_mode = ctx.attr.analysis_mode,
        is_analyzer = False,
        is_language_specific_analyzer = False,
        analyzer_configs = ctx.files.analyzer_configs,
        compiler_options = ctx.attr.compiler_options,
        interceptors_namespaces = ctx.attr.interceptors_namespaces,
        excluded_analyzers = ctx.attr.excluded_analyzers,
        enable_request_delegate_generator = ctx.attr.enable_request_delegate_generator,
        enable_configuration_binding_generator = ctx.attr.enable_configuration_binding_generator,
    )

def _csharp_test_impl(ctx):
    return build_binary(ctx, _compile_action, get_toolchain(ctx))

csharp_test = rule(
    _csharp_test_impl,
    doc = """Compiles a C# executable and runs it as a test.""" + BINARY_OUTPUT_GROUPS_DOC,
    initializer = target_rid_initializer,
    attrs = CSHARP_BINARY_COMMON_ATTRS,
    test = True,
    toolchains = [
        "//dotnet/toolchain:toolchain_type",
    ],
    cfg = tfm_transition,
)
