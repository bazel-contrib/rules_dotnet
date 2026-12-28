"""
Rule for compiling F# binaries.
"""

load("@bazel_skylib//lib:dicts.bzl", "dicts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "//dotnet/private:common.bzl",
    "get_compiler_wrapper",
    "get_fsharp_compiler_worker",
    "get_toolchain",
    "is_debug",
    "uses_persistent_compiler_worker",
)
load("//dotnet/private/rules/common:attrs.bzl", "FSHARP_BINARY_COMMON_ATTRS", "WINEXE_ATTRS")
load("//dotnet/private/rules/common:binary.bzl", "BINARY_OUTPUT_GROUPS_DOC", "build_binary")
load("//dotnet/private/rules/common:resx.bzl", "split_resources")
load("//dotnet/private/rules/content_files:content_files.bzl", "resolve_content_file_mappings")
load("//dotnet/private/rules/fsharp/actions:fsharp_assembly.bzl", "AssemblyAction")
load("//dotnet/private/sdk:packs.bzl", "resolve_framework_references")
load("//dotnet/private/transitions:tfm_transition.bzl", "target_rid_initializer", "tfm_transition")

def _compile_action(ctx, tfm, toolchain):
    resources = split_resources(ctx)
    return AssemblyAction(
        ctx.actions,
        get_compiler_wrapper(ctx, toolchain),
        compiler_worker = get_fsharp_compiler_worker(ctx),
        persistent_worker = uses_persistent_compiler_worker(ctx),
        label = ctx.label,
        debug = is_debug(ctx),
        embed_sources = ctx.attr.embed_sources,
        defines = ctx.attr.defines,
        deps = ctx.attr.deps,
        exports = [],
        targeting_pack = ctx.attr._targeting_pack[0],
        internals_visible_to = ctx.attr.internals_visible_to,
        keyfile = ctx.file.keyfile,
        # MSBuild passes no --langversion for F#; fsc then defaults to latest.
        langversion = ctx.attr.langversion,
        resources = resources.files,
        resx = resources.resx,
        srcs = ctx.files.srcs,
        data = ctx.files.data,
        appsetting_files = ctx.files.appsetting_files,
        content_file_mappings = resolve_content_file_mappings(ctx.attr.content_files, ctx.label),
        compile_data = ctx.files.compile_data,
        out = ctx.attr.out,
        target = "winexe" if ctx.attr.winexe else "exe",
        target_name = ctx.attr.name,
        target_framework = tfm,
        version = ctx.attr.version,
        user_secrets_id = ctx.attr.user_secrets_id,
        toolchain = toolchain,
        strict_deps = toolchain.strict_deps[BuildSettingInfo].value,
        generate_documentation_file = ctx.attr.generate_documentation_file,
        treat_warnings_as_errors = ctx.attr.treat_warnings_as_errors,
        warnings_as_errors = ctx.attr.warnings_as_errors,
        warnings_not_as_errors = ctx.attr.warnings_not_as_errors,
        warning_level = ctx.attr.warning_level,
        nowarn = ctx.attr.nowarn,
        nullable = ctx.attr.nullable,
        project_sdk = ctx.attr.project_sdk,
        frameworks = resolve_framework_references(ctx.attr.project_sdk, getattr(ctx.attr, "framework_references", [])),
        compiler_options = ctx.attr.compiler_options,
    )

def _binary_private_impl(ctx):
    return build_binary(ctx, _compile_action, get_toolchain(ctx), winexe = ctx.attr.winexe)

fsharp_binary = rule(
    _binary_private_impl,
    doc = """Compiles an F# executable.""" + BINARY_OUTPUT_GROUPS_DOC,
    initializer = target_rid_initializer,
    attrs = dicts.add(FSHARP_BINARY_COMMON_ATTRS, WINEXE_ATTRS),
    executable = True,
    toolchains = [
        "//dotnet/toolchain:toolchain_type",
    ],
    cfg = tfm_transition,
)
