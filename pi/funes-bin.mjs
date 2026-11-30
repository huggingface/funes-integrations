// Where funes is, for the extension's `funes mcp` and for its worker.
import { accessSync, constants, statSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, isAbsolute, join, resolve } from "node:path";

function executable(path) {
  try {
    accessSync(path, constants.X_OK);
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

// FUNES_BIN, else the first funes on PATH, else one in a common install directory (an agent can run
// with a minimal PATH, launched from an IDE). A path in FUNES_BIN is made absolute, as the worker
// runs in another directory. A relative PATH entry names a directory of the project pi runs in, so
// it is skipped. Windows lets an entry be quoted.
export function findFunes() {
  const windows = process.platform === "win32";
  const bin = process.env.FUNES_BIN;
  if (bin) return !isAbsolute(bin) && (windows ? /[\\/]/ : /\//).test(bin) ? resolve(bin) : bin;
  const home = homedir();
  const dirs = (process.env.PATH ?? "")
    .split(delimiter)
    .map((dir) => (windows ? dir.replace(/^"(.*)"$/, "$1") : dir))
    .filter((dir) => isAbsolute(dir));
  dirs.push(join(home, ".local", "bin"));
  if (!windows) dirs.push("/opt/homebrew/bin", "/usr/local/bin", join(home, "go", "bin"), "/usr/bin", "/bin");
  return dirs.map((dir) => join(dir, windows ? "funes.exe" : "funes")).find(executable);
}
