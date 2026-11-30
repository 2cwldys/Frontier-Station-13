import fs from "node:fs";
import path from "node:path";
import Juke from "../juke/index.js";

/**
 * OpenDream toolchain wrappers, the counterpart of byond.ts.
 *
 * The engine is the `engine/` submodule (Frontier-Station-13-OpenDream). Its
 * own build drops each project under engine/bin/<Project>/ (the OutputPath in
 * every .csproj there), which is where these look by default. Override with
 * OPENDREAM_ENGINE_DIR / OPENDREAM_BIN_DIR to point at a build elsewhere, and
 * DOTNET_EXE / DOTNET_ROOT to pick a dotnet that is not on PATH.
 */
export const ENGINE_DIR = process.env.OPENDREAM_ENGINE_DIR || "engine";
const BIN_DIR = process.env.OPENDREAM_BIN_DIR || path.join(ENGINE_DIR, "bin");
export const DMCOMPILER_DLL = path.join(BIN_DIR, "DMCompiler", "DMCompiler.dll");
export const SERVER_DLL = path.join(BIN_DIR, "Content.Server", "Robust.Server.dll");
export const CLIENT_DLL = path.join(BIN_DIR, "Content.Client", "OpenDreamClient.dll");

/** Projects BuildEngine() builds by default: enough to compile and host. */
const ENGINE_PROJECTS = [
  "DMCompiler/DMCompiler.csproj",
  "OpenDreamServer/OpenDreamServer.csproj",
];

function dotnetExe(): string {
  if (process.env.DOTNET_EXE) {
    return process.env.DOTNET_EXE;
  }
  if (process.env.DOTNET_ROOT) {
    const candidate = path.join(
      process.env.DOTNET_ROOT,
      process.platform === "win32" ? "dotnet.exe" : "dotnet",
    );
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  return "dotnet";
}

function requireFile(file: string, hint: string): void {
  if (!fs.existsSync(file)) {
    Juke.logger.error(`'${file}' not found. ${hint}`);
    throw new Juke.ExitCode(1);
  }
}

type BuildEngineOptions = Partial<{
  configuration: string;
  /** Also build the client (pulls CEF and the other client natives). */
  client: boolean;
}>;

export async function BuildEngine(options: BuildEngineOptions = {}): Promise<void> {
  requireFile(
    path.join(ENGINE_DIR, ENGINE_PROJECTS[0]),
    "The engine submodule is empty. Run: git submodule update --init --recursive",
  );
  const projects = [...ENGINE_PROJECTS];
  if (options.client) {
    projects.push("OpenDreamClient/OpenDreamClient.csproj");
  }
  for (const project of projects) {
    await Juke.exec(dotnetExe(), [
      "build",
      path.join(ENGINE_DIR, project),
      "-c",
      options.configuration ?? "Release",
      "-nodeReuse:false",
    ]);
  }
}

type CompileOptions = Partial<{
  defines: string[];
  /** The DM_VERSION.DM_BUILD the code is compiled as, e.g. "516.1689". */
  dmVersion: string;
  suppressUnimplemented: boolean;
  warningsAsErrors: boolean;
  verbose: boolean;
}>;

/** Compiles a .dme with DMCompiler. The output is <name>.json beside the .dme. */
export async function DMCompiler(
  dmeFile: string,
  options: CompileOptions = {},
): Promise<Juke.ExecReturn> {
  requireFile(
    DMCOMPILER_DLL,
    "Build the engine first: build.bat engine (or dotnet build engine/DMCompiler/DMCompiler.csproj -c Release).",
  );
  const args = [DMCOMPILER_DLL];
  if (options.dmVersion) {
    args.push(`--version=${options.dmVersion}`);
  }
  if (options.suppressUnimplemented) {
    args.push("--suppress-unimplemented");
  }
  if (options.verbose) {
    args.push("--verbose");
  }
  const defines = options.defines ?? [];
  if (defines.length > 0) {
    Juke.logger.info("Using defines:", defines.join(", "));
  }
  for (const define of defines) {
    // DMCompiler's tokenizer splits a single "--define=KEY=VAL" token on every
    // "=" and keeps only the middle part; the two-token form keeps VAL intact.
    if (define.includes("=")) {
      args.push("--define", define);
    } else {
      args.push(`--define=${define}`);
    }
  }
  args.push(dmeFile);
  const result = await Juke.exec(dotnetExe(), args);
  if (options.warningsAsErrors && /^.*\bwarning\b/im.test(result.combined)) {
    Juke.logger.error("Compile warnings treated as errors");
    throw new Juke.ExitCode(2);
  }
  return result;
}

type ServerOptions = {
  jsonFile: string;
  port?: string | null;
};

/** Runs the OpenDream server (Robust.Server) on a compiled .json. */
export async function OpenDreamServer(
  options: ServerOptions,
  ...args: string[]
): Promise<Juke.ExecReturn> {
  requireFile(SERVER_DLL, "Build the engine first: build.bat engine");
  requireFile(options.jsonFile, "Compile first: build.bat opendream");
  const serverArgs = [SERVER_DLL, "--cvar", `opendream.json_path=${options.jsonFile}`];
  if (options.port) {
    serverArgs.push("--cvar", `net.port=${options.port}`);
  }
  return Juke.exec(dotnetExe(), [...serverArgs, ...args]);
}
