"""Builds an F# assembly with the compiler worker on or off."""

_WORKER = str(Label("//dotnet/settings:use_compiler_worker"))

def _worker_transition_impl(_settings, attr):
    return {_WORKER: attr.compiler_worker}

_worker_transition = transition(
    implementation = _worker_transition_impl,
    inputs = [],
    outputs = [_WORKER],
)

def _compiled_dll_impl(ctx):
    dlls = [f for f in ctx.attr.library[0][DefaultInfo].files.to_list() if f.extension == "dll"]
    if len(dlls) != 1:
        fail("Expected one assembly from {}, got {}".format(ctx.attr.library.label, dlls))

    # Both builds of the library have the same runfiles path, so each is
    # linked under the name of the target that asks for it.
    dll = ctx.actions.declare_file(ctx.label.name + ".dll")
    ctx.actions.symlink(output = dll, target_file = dlls[0])
    return [DefaultInfo(files = depset([dll]))]

compiled_dll = rule(
    implementation = _compiled_dll_impl,
    doc = "The assembly of `library`, compiled with the worker on or off.",
    attrs = {
        "compiler_worker": attr.bool(mandatory = True),
        "library": attr.label(cfg = _worker_transition, mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)
