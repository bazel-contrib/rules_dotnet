// Package dotnetconfig holds the per-directory configuration of the C#
// Gazelle extension: directive values, inherited down the directory tree.
package dotnetconfig

import (
	"fmt"
	"path"
	"sort"
	"strings"
)

// Directive names.
const (
	// DotnetTargetFrameworks sets the target framework(s) of generated
	// targets. Comma-separated. Required at the repository root.
	DotnetTargetFrameworks = "dotnet_target_frameworks"
	// DotnetNugetRepoPrefix sets the repository prefix of NuGet labels.
	// Defaults to "nuget.".
	DotnetNugetRepoPrefix = "dotnet_nuget_repo_prefix"
	// DotnetResolve maps a namespace to one or more Bazel labels:
	// "# gazelle:dotnet_resolve <namespace> <label> [<label>...]". Repeatable.
	DotnetResolve = "dotnet_resolve"
	// DotnetTestFramework forces the test framework of detected test files:
	// "nunit", "xunit" or "mstest". Empty means auto-detect.
	DotnetTestFramework = "dotnet_test_framework"
	// DotnetGenerateBinary toggles csharp_binary generation: "true"/"false".
	// Defaults to "true".
	DotnetGenerateBinary = "dotnet_generate_binary"
	// DotnetProjectSdk sets the project_sdk attr of generated targets.
	// Defaults to "default", or auto-detects "web" when sources import
	// ASP.NET Core shared-framework namespaces and this directive is unset.
	DotnetProjectSdk = "dotnet_project_sdk"
	// DotnetNullable sets the nullable attr of generated C# targets.
	// Valid values are "disable", "enable", "warnings" and "annotations".
	DotnetNullable = "dotnet_nullable"
	// DotnetImplicitUsings sets the implicit_usings attr of generated C# targets.
	// Valid values are "disable" and "enable".
	DotnetImplicitUsings = "dotnet_implicit_usings"
	// DotnetVisibility adds a visibility entry to generated targets.
	// Repeatable. Defaults to "//visibility:public".
	DotnetVisibility = "dotnet_visibility"
	// DotnetUnresolvedImports controls unresolved imports: "warn" or "error".
	// Defaults to "warn".
	DotnetUnresolvedImports = "dotnet_unresolved_imports"
	// DotnetInterceptorsNamespaces sets the interceptors_namespaces attr of
	// generated C# targets. Comma-separated; replaces parent value (empty
	// clears).
	DotnetInterceptorsNamespaces = "dotnet_interceptors_namespaces"
)

// Configs maps Bazel package paths to their Config.
type Configs map[string]*Config

// ParentForPackage returns the Config of the parent Bazel package.
func (c *Configs) ParentForPackage(pkg string) *Config {
	dir := path.Dir(pkg)
	if dir == "." {
		dir = ""
	}
	return (map[string]*Config)(*c)[dir]
}

// Config is the extension configuration for one Bazel package.
type Config struct {
	repoRoot                         string
	targetFrameworks                 []string
	nugetRepoPrefix                  string
	resolves                         map[string][]string
	testFramework                    string
	generateBinary                   bool
	projectSdk                       string
	projectSdkConfigured             bool
	nullable                         string
	nullableConfigured               bool
	implicitUsings                   bool
	implicitUsingsConfigured         bool
	visibility                       []string
	interceptorsNamespaces           []string
	interceptorsNamespacesConfigured bool
	unresolvedImports                string
	nugetLockFile                    string
}

// New returns the root Config with default values.
func New(repoRoot string) *Config {
	return &Config{
		repoRoot:                 repoRoot,
		nugetRepoPrefix:          "nuget.",
		resolves:                 map[string][]string{},
		generateBinary:           true,
		projectSdk:               "default",
		nullable:                 "",
		nullableConfigured:       false,
		implicitUsings:           false,
		implicitUsingsConfigured: false,
		unresolvedImports:        "warn",
		nugetLockFile:            "nuget_resolve.json",
	}
}

// NewChild returns a child Config that inherits all values. Maps and lists
// are cloned so child changes never leak into the parent.
func (c *Config) NewChild() *Config {
	child := *c
	child.targetFrameworks = append([]string(nil), c.targetFrameworks...)
	child.resolves = make(map[string][]string, len(c.resolves))
	for ns, labels := range c.resolves {
		child.resolves[ns] = append([]string(nil), labels...)
	}
	child.visibility = append([]string(nil), c.visibility...)
	child.interceptorsNamespaces = append([]string(nil), c.interceptorsNamespaces...)
	return &child
}

// TargetFrameworks returns the configured target frameworks.
func (c *Config) TargetFrameworks() []string { return c.targetFrameworks }

// SetTargetFrameworks parses a comma-separated list of TFMs, replacing any
// previously set list.
func (c *Config) SetTargetFrameworks(value string) {
	c.targetFrameworks = nil
	for _, tfm := range strings.Split(value, ",") {
		if tfm = strings.TrimSpace(tfm); tfm != "" {
			c.targetFrameworks = append(c.targetFrameworks, tfm)
		}
	}
}

// NugetRepoPrefix returns the repository prefix for NuGet labels.
func (c *Config) NugetRepoPrefix() string { return c.nugetRepoPrefix }

// SetNugetRepoPrefix sets the repository prefix for NuGet labels.
func (c *Config) SetNugetRepoPrefix(prefix string) { c.nugetRepoPrefix = prefix }

// AddResolve parses "<namespace> <label> [<label>...]" and records the override.
func (c *Config) AddResolve(value string) error {
	parts := strings.Fields(value)
	if len(parts) < 2 {
		return fmt.Errorf("expected \"<namespace> <label> [<label>...]\", got %q", value)
	}
	c.resolves[parts[0]] = append([]string(nil), parts[1:]...)
	return nil
}

// ResolveOverride returns the label overrides for namespace, if any.
func (c *Config) ResolveOverride(namespace string) ([]string, bool) {
	labels, ok := c.resolves[namespace]
	if !ok {
		return nil, false
	}
	return append([]string(nil), labels...), true
}

// TestFramework returns the forced test framework, "" for auto-detect.
func (c *Config) TestFramework() string { return c.testFramework }

// SetTestFramework validates and sets the forced test framework.
func (c *Config) SetTestFramework(value string) error {
	switch value {
	case "nunit", "xunit", "mstest":
		c.testFramework = value
		return nil
	}
	return fmt.Errorf("possible values are nunit/xunit/mstest, got %q", value)
}

// GenerateBinary returns whether csharp_binary rules are generated.
func (c *Config) GenerateBinary() bool { return c.generateBinary }

// SetGenerateBinary sets whether csharp_binary rules are generated.
func (c *Config) SetGenerateBinary(v bool) { c.generateBinary = v }

// ProjectSdk returns the project_sdk attr value for generated targets.
func (c *Config) ProjectSdk() string { return c.projectSdk }

// ProjectSdkConfigured reports whether dotnet_project_sdk was explicitly set
// by a directive.
func (c *Config) ProjectSdkConfigured() bool { return c.projectSdkConfigured }

// SetProjectSdk sets the project_sdk attr value for generated targets.
func (c *Config) SetProjectSdk(v string) {
	c.projectSdk = v
	c.projectSdkConfigured = true
}

// Nullable returns the nullable value and whether a directive configured it.
// The empty, unconfigured state is distinct from the rule default "disable".
func (c *Config) Nullable() (string, bool) { return c.nullable, c.nullableConfigured }

// SetNullable validates and sets the nullable directive value.
func (c *Config) SetNullable(value string) error {
	switch value {
	case "disable", "enable", "warnings", "annotations":
		c.nullable = value
		c.nullableConfigured = true
		return nil
	}
	return fmt.Errorf("possible values are disable/enable/warnings/annotations, got %q", value)
}

// ImplicitUsings returns the boolean value and whether a directive configured it.
// False, false means unset; false, true means explicitly disabled.
func (c *Config) ImplicitUsings() (bool, bool) {
	return c.implicitUsings, c.implicitUsingsConfigured
}

// SetImplicitUsings validates and sets the implicit-usings directive value.
func (c *Config) SetImplicitUsings(value string) error {
	switch value {
	case "disable":
		c.implicitUsings = false
	case "enable":
		c.implicitUsings = true
	default:
		return fmt.Errorf("possible values are disable/enable, got %q", value)
	}
	c.implicitUsingsConfigured = true
	return nil
}

// AddVisibility appends a visibility entry.
func (c *Config) AddVisibility(v string) { c.visibility = append(c.visibility, v) }

// Visibility returns the configured visibility, defaulting to public.
func (c *Config) Visibility() []string {
	if len(c.visibility) == 0 {
		return []string{"//visibility:public"}
	}
	return c.visibility
}

// InterceptorsNamespaces returns a copy of the configured interceptor
// namespaces and whether a directive configured them.
func (c *Config) InterceptorsNamespaces() ([]string, bool) {
	if !c.interceptorsNamespacesConfigured {
		return nil, false
	}
	if len(c.interceptorsNamespaces) == 0 {
		return nil, true
	}
	return append([]string(nil), c.interceptorsNamespaces...), true
}

// SetInterceptorsNamespaces parses a comma-separated list of namespaces,
// replacing any previously set list. An empty value clears the list while
// keeping the directive marked as configured.
func (c *Config) SetInterceptorsNamespaces(value string) {
	seen := map[string]bool{}
	var out []string
	for _, ns := range strings.Split(value, ",") {
		if ns = strings.TrimSpace(ns); ns != "" && !seen[ns] {
			seen[ns] = true
			out = append(out, ns)
		}
	}
	sort.Strings(out)
	c.interceptorsNamespaces = out
	c.interceptorsNamespacesConfigured = true
}

// UnresolvedImports returns "warn" or "error".
func (c *Config) UnresolvedImports() string { return c.unresolvedImports }

// SetUnresolvedImports validates and sets unresolved-import handling.
func (c *Config) SetUnresolvedImports(value string) error {
	switch value {
	case "warn", "error":
		c.unresolvedImports = value
		return nil
	}
	return fmt.Errorf("possible values are warn/error, got %q", value)
}

// NugetLockFile returns the nuget_resolve.json path relative to the repo root.
func (c *Config) NugetLockFile() string { return c.nugetLockFile }

// SetNugetLockFile sets the nuget_resolve.json path relative to the repo root.
func (c *Config) SetNugetLockFile(v string) { c.nugetLockFile = v }

// NugetLabel returns the label of a NuGet package:
// "@<repo prefix><first target framework>//<lowercase package id>".
// It must only be called when TargetFrameworks() is non-empty.
func (c *Config) NugetLabel(packageID string) string {
	return fmt.Sprintf("@%s%s//%s", c.nugetRepoPrefix, c.targetFrameworks[0], strings.ToLower(packageID))
}
