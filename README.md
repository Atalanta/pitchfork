# pitchfork

`pitchfork` creates an F# solution with an application project and a test project, so you don't have to type the usual `dotnet new` sequence again.

The default follows the note "Bootstrap an F# solution with Expecto": a solution, `src/NAME`, `tests/NAME.Tests`, an Expecto reference, a project reference, and `Tests.fs` listed before `Program.fs`. It also adds the two adapter packages through which `dotnet test` finds Expecto tests, and sets `GenerateProgramFile` to false. The solution file is `.slnx`.

`dotnet run --project tests/NAME.Tests` runs the tests in any case. `dotnet test` runs them only when the adapter packages are present, and the script adds them by default. Expecto itself is a console program, and `dotnet test` is a different runner that finds Expecto tests only through an adapter.

`--sprout` uses Sprout instead of Expecto. Sprout has no `dotnet test` adapter. The generated program calls `runTestSuite`, and the tests run with `dotnet run`.

`--reqnroll` adds a scenario project. Reqnroll hosts feature files in C# or VB, so `tests/NAME.Specs` is C# and `tests/NAME.Bindings` is F#. The specs project references the bindings and lists them in `reqnroll.json`. You can combine `--reqnroll` with either unit-test style. The first time, the script installs `Reqnroll.Templates.DotNet` if that template is not already installed.

`perl pitchfork.pl MyApp --reqnroll` creates:

```text
MyApp/
  MyApp.slnx
  src/MyApp/
  tests/MyApp.Tests/
  tests/MyApp.Specs/      C#, feature files
  tests/MyApp.Bindings/   F#, step definitions
```

## Requirements

- Perl 5.34 or later. The script uses only modules that ship with Perl.
- The .NET 10 SDK or later, on `PATH`.
- Git, unless you pass `--no-git`. The script also runs Git to check whether the directory is already inside a work tree.

To get all three, run this in the repository:

```sh
nix develop
```

It starts a shell with the .NET 10 SDK, Perl and Git, and turns off the SDK's telemetry and welcome banner. Without Nix, install the .NET SDK from <https://dotnet.microsoft.com/download>, and Perl and Git from your system's package manager.

## Use

From a checkout:

```sh
perl pitchfork.pl MyApp
perl pitchfork.pl MyApp --sprout
perl pitchfork.pl MyApp --reqnroll
perl pitchfork.pl MyApp --sprout --reqnroll --output ~/Developer/MyApp
```

The script prints the command that runs the tests.

The script initialises a git repository on `main` when the destination is not already inside one. `--no-git` skips that.

To put the command on `PATH`:

```sh
ln -s "$PWD/pitchfork.pl" ~/.local/bin/pitchfork
pitchfork MyApp
```

## Tests

```sh
prove t
```

The tests run the script against a stand-in for `dotnet`, so they restore no packages and make no network requests.

## Licence

GPL-3.0-or-later. See `LICENSE`.
