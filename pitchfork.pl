#!/usr/bin/env perl

use v5.34;
use strict;
use warnings;
use utf8;
use feature 'signatures';
no warnings 'experimental::signatures';

use Cwd qw(getcwd);
use File::Path qw(make_path);
use File::Spec;
use Getopt::Long qw(GetOptions);

my $USAGE = <<'USAGE';
usage: pitchfork.pl NAME [--output DIRECTORY] [--sprout] [--reqnroll] [--no-git]
       pitchfork.pl --help

NAME is the F# project name, such as MyApp. It must start with a letter
and then use only letters, digits and underscores.

Creates DIRECTORY, or ./NAME, holding:

  NAME.slnx
  src/NAME/
  tests/NAME.Tests/

The test project references the application. By default it uses Expecto,
with the adapter through which dotnet test finds the tests. --sprout
uses Sprout instead, and those tests run with dotnet run.

--reqnroll adds tests/NAME.Specs and tests/NAME.Bindings. Reqnroll hosts
feature files in C# or VB, so the specs project is C#. The step
definitions are F#. It can be combined with either unit-test style.

Initialises a git repository on main when the directory is not already
inside one. --no-git skips that.
USAGE

# A project name is also a directory name and an assembly name. This
# matches a letter, then letters, digits or underscores, and nothing
# that could be a path.
my $PROJECT_NAME = qr/\A[A-Za-z][A-Za-z0-9_]*\z/;

sub name_problem ($name) {
    return 'missing project name' if !defined $name || $name eq '';
    return "$name is not an F# project name. "
        . 'Use a letter, then letters, digits or underscores, such as MyApp.'
        if $name !~ $PROJECT_NAME;
    return;
}

sub blocking_entries (@entries) {
    return sort grep { $_ ne '.' && $_ ne '..' && $_ ne '.git' } @entries;
}

sub destination_message (@entries) {
    return 'destination already has: ' . join(', ', @entries);
}

sub unit_test_package ($style) {
    return 'Expecto' if $style eq 'expecto';
    return 'dlidstrom.Sprout' if $style eq 'sprout';
    die "unknown test style $style\n";
}

sub commands_for (%args) {
    my $name = $args{name};
    my $app = "src/$name";
    my $tests = "tests/$name.Tests";
    my @commands = (
        ['dotnet', 'new', 'sln', '-n', $name, '--no-update-check'],
        ['dotnet', 'new', 'console', '-lang', 'F#', '-o', $app, '-n', $name,
            '--no-update-check'],
        ['dotnet', 'new', 'console', '-lang', 'F#', '-o', $tests, '-n', "$name.Tests",
            '--no-update-check'],
        ['dotnet', 'sln', 'add', "$app/$name.fsproj", "$tests/$name.Tests.fsproj"],
        ['dotnet', 'add', $tests, 'package', unit_test_package($args{style})],
        ['dotnet', 'add', $tests, 'reference', "$app/$name.fsproj"],
        ['dotnet', 'new', 'gitignore', '--no-update-check'],
    );
    return @commands;
}

# Added after GenerateProgramFile is false. Test.Sdk warns on restore if
# the property is still missing.
sub adapter_commands ($name) {
    my $tests = "tests/$name.Tests";
    return (
        ['dotnet', 'add', $tests, 'package', 'Microsoft.NET.Test.Sdk'],
        ['dotnet', 'add', $tests, 'package', 'YoloDev.Expecto.TestSdk'],
    );
}

sub tests_source () {
    return <<'FSHARP';
module Tests

open Expecto

[<Tests>]
let tests =
    testList "smoke" [
        test "addition works" { Expect.equal (1 + 1) 2 "1 + 1 should be 2" }
    ]
FSHARP
}

sub test_program_source () {
    return <<'FSHARP';
open Expecto

[<EntryPoint>]
let main argv = runTestsInAssemblyWithCLIArgs [] argv
FSHARP
}

sub version_less ($left, $right) {
    my @left = split /[.]/, $left;
    my @right = split /[.]/, $right;
    for my $index (0 .. 2) {
        my $before = $left[$index] // 0;
        my $after = $right[$index] // 0;
        return 1 if $before < $after;
        return 0 if $before > $after;
    }
    return 0;
}

sub package_version ($text, $package) {
    my ($version) = $text =~ /<PackageReference Include="\Q$package\E" Version="([^"]+)"/;
    return $version;
}

sub pin_fsharp_core ($text, $version) {
    return $text if $text =~ /Update="FSharp\.Core"/;
    my $line = qq{    <PackageReference Update="FSharp.Core" Version="$version" />};
    my $count = ($text =~ s{(<PackageReference Include="dlidstrom\.Sprout"[^>]*/>)}{$1\n$line});
    die "could not record the FSharp.Core version Sprout needs\n" unless $count == 1;
    return $text;
}

sub nuget_packages () {
    return $ENV{NUGET_PACKAGES} if defined $ENV{NUGET_PACKAGES} && $ENV{NUGET_PACKAGES} ne '';
    die "HOME is not set, so the NuGet cache cannot be found\n"
        unless defined $ENV{HOME} && $ENV{HOME} ne '';
    return File::Spec->catdir($ENV{HOME}, '.nuget', 'packages');
}

sub sprout_fsharp_core_version ($version) {
    my $nuspec = File::Spec->catfile(
        nuget_packages(), 'dlidstrom.sprout', $version, 'dlidstrom.sprout.nuspec',
    );
    die "Sprout $version is not in the NuGet cache at $nuspec\n" unless -f $nuspec;
    my ($required) = read_raw($nuspec) =~ /id="FSharp\.Core" version="([^"]+)"/;
    die "Sprout $version does not say which FSharp.Core it needs\n" unless defined $required;
    return $required;
}

sub sdk_fsharp_core ($assets) {
    die "the application restore did not write $assets\n" unless -f $assets;
    my ($version) = read_raw($assets) =~ /FSharp\.Core\/([0-9]+[.][0-9]+[.][0-9]+)/;
    die "the application restore does not name an FSharp.Core version\n" unless defined $version;
    return $version;
}

sub needed_fsharp_core ($root, $name) {
    my $project = under($root, "tests/$name.Tests/$name.Tests.fsproj");
    my $sprout = package_version(read_raw($project), 'dlidstrom.Sprout');
    die "Sprout was not added to the test project\n" unless defined $sprout;
    my $required = sprout_fsharp_core_version($sprout);
    my $available = sdk_fsharp_core(under($root, "src/$name/obj/project.assets.json"));
    return if !version_less($available, $required);
    return $required;
}

sub sprout_program ($name) {
    return <<"FSHARP";
open Sprout

let context = describe

let suite = describe "$name" {
    it "passes a smoke test" {
        1 + 1 |> shouldEqual 2
    }
}

[<EntryPoint>]
let main _ =
    suite
    |> runTestSuite
    |> Async.RunSynchronously
    |> Array.filter _.Outcome.IsFailed
    |> Array.length
FSHARP
}

sub smoke_feature ($name) {
    return <<"GHERKIN";
Feature: $name

Scenario: The application is wired up
    Given the application is ready
    Then it can be referenced
GHERKIN
}

sub binding_source ($name) {
    return <<"FSHARP";
namespace $name.Bindings

open Reqnroll

[<Binding>]
module Steps =

    [<Given("the application is ready")>]
    let theApplicationIsReady () = ()

    [<Then("it can be referenced")>]
    let itCanBeReferenced () = ()
FSHARP
}

sub reqnroll_config ($name) {
    return <<"JSON";
{
  "\$schema": "https://schemas.reqnroll.net/reqnroll-config-latest.json",
  "bindingAssemblies": [
    { "assembly": "$name.Bindings" }
  ]
}
JSON
}

# F# compiles files in the order listed. Tests.fs must precede Program.fs.
# /e reuses the captured indent; a variable on the replacement side would not.
sub order_test_sources ($text) {
    die "test project already lists Tests.fs\n" if $text =~ /<Compile Include="Tests\.fs"/;
    my $count = 0;
    $text =~ s{([ \t]*)<Compile Include="Program\.fs" />}{
        $count++;
        "$1<Compile Include=\"Tests.fs\" />\n$1<Compile Include=\"Program.fs\" />"
    }ge;
    die "test project does not list Program.fs once\n" unless $count == 1;
    return $text;
}

# Microsoft.NET.Test.Sdk warns unless the first PropertyGroup says not to
# generate a program file. The project's own Program.fs is the entry point.
sub disable_generated_program ($text) {
    die "test project already sets GenerateProgramFile\n" if $text =~ /<GenerateProgramFile>/;
    my $count = ($text =~ s{([ \t]*)</PropertyGroup>}
        {    <GenerateProgramFile>false</GenerateProgramFile>\n$1</PropertyGroup>});
    die "test project has no PropertyGroup\n" unless $count == 1;
    return $text;
}

# Reqnroll.Templates.DotNet 3.3.4 offers these and no others.
my %REQNROLL_FRAMEWORKS = map { $_ => 1 } qw(net8.0 net9.0 net10.0 net462 net472 net481);

sub target_framework ($text) {
    my ($framework) = $text =~ /<TargetFramework>([^<]+)<\/TargetFramework>/;
    die "application project does not set TargetFramework\n" unless defined $framework;
    return $framework;
}

sub reqnroll_framework_problem ($framework) {
    return if $REQNROLL_FRAMEWORKS{$framework};
    return "Reqnroll's project template has no $framework. "
        . 'It supports net8.0, net9.0, net10.0, net462, net472 and net481.';
}

sub reqnroll_commands (%args) {
    my $name = $args{name};
    my $framework = $args{framework};
    my $specs = "tests/$name.Specs";
    my $bindings = "tests/$name.Bindings";
    my $app = "src/$name/$name.fsproj";
    return (
        ['dotnet', 'new', 'reqnroll-project', '-n', "$name.Specs", '-o', $specs,
            '-f', $framework, '--no-update-check'],
        ['dotnet', 'new', 'classlib', '-lang', 'F#', '-n', "$name.Bindings",
            '-o', $bindings, '--no-update-check'],
        ['dotnet', 'sln', 'add', "$specs/$name.Specs.csproj",
            "$bindings/$name.Bindings.fsproj"],
        ['dotnet', 'add', $specs, 'reference', $app],
        ['dotnet', 'add', $specs, 'reference', "$bindings/$name.Bindings.fsproj"],
        ['dotnet', 'add', $bindings, 'reference', $app],
        ['dotnet', 'add', $bindings, 'package', 'Reqnroll'],
    );
}

sub replace_compile ($text, $from, $to) {
    my $count = 0;
    $text =~ s{([ \t]*)<Compile Include="\Q$from\E" />}{
        $count++;
        qq{$1<Compile Include="$to" />}
    }ge;
    die "project does not list $from once\n" unless $count == 1;
    return $text;
}

sub under ($root, $relative) {
    my @parts = split m{/}, $relative;
    return File::Spec->catfile($root, @parts);
}

sub generate (%args) {
    my $root = $args{root};
    my $name = $args{name};
    my $run = $args{run};
    my $read = $args{read};
    my $write = $args{write};
    my @blocking = blocking_entries(@{ $args{entries} });
    die destination_message(@blocking) . "\n" if @blocking;

    my $style = $args{style};
    $run->($root, @$_) for commands_for(name => $name, style => $style);
    write_unit_tests(%args);

    if ($args{reqnroll}) {
        write_reqnroll(%args);
    }

    $run->($root, 'git', 'init', '-b', 'main') if $args{init_git};
    return;
}

sub write_unit_tests (%args) {
    my $root = $args{root};
    my $name = $args{name};
    my $write = $args{write};
    my $read = $args{read};
    my $run = $args{run};
    my $tests = "tests/$name.Tests";
    if ($args{style} eq 'sprout') {
        $write->(under($root, "$tests/Program.fs"), sprout_program($name));
        my $pin = needed_fsharp_core($root, $name);
        if (defined $pin) {
            my $fsproj = under($root, "$tests/$name.Tests.fsproj");
            $write->($fsproj, pin_fsharp_core($read->($fsproj), $pin));
        }
        return;
    }

    $write->(under($root, "$tests/Tests.fs"), tests_source());
    $write->(under($root, "$tests/Program.fs"), test_program_source());
    my $fsproj = under($root, "$tests/$name.Tests.fsproj");
    my $updated = disable_generated_program(order_test_sources($read->($fsproj)));
    $write->($fsproj, $updated);
    $run->($root, @$_) for adapter_commands($name);
    return;
}

sub write_reqnroll (%args) {
    my $root = $args{root};
    my $name = $args{name};
    my $run = $args{run};
    my $read = $args{read};
    my $write = $args{write};
    my $remove_file = $args{remove_file};
    my $remove_dir = $args{remove_dir};
    $run->($root, 'dotnet', 'new', 'install', 'Reqnroll.Templates.DotNet')
        unless $args{template_present}->();

    my $framework = target_framework($read->(under($root, "src/$name/$name.fsproj")));
    my $problem = reqnroll_framework_problem($framework);
    die "$problem\n" if defined $problem;
    $run->($root, @$_) for reqnroll_commands(name => $name, framework => $framework);

    my $specs = "tests/$name.Specs";
    my $bindings = "tests/$name.Bindings";
    $remove_file->(under($root, "$specs/Features/Calculator.feature"));
    $remove_file->(under($root, "$specs/StepDefinitions/CalculatorStepDefinitions.cs"));
    $remove_dir->(under($root, "$specs/StepDefinitions"));
    $write->(under($root, "$specs/Features/Smoke.feature"), smoke_feature($name));
    $write->(under($root, "$specs/reqnroll.json"), reqnroll_config($name));
    $write->(under($root, "$bindings/Steps.fs"), binding_source($name));
    my $fsproj = under($root, "$bindings/$name.Bindings.fsproj");
    $write->($fsproj, replace_compile($read->($fsproj), 'Library.fs', 'Steps.fs'));
    $remove_file->(under($root, "$bindings/Library.fs"));
    return;
}

sub read_raw ($path) {
    open my $handle, '<:raw', $path or die "cannot read $path: $!\n";
    my $text = do { local $/; <$handle> };
    my $error = $!;
    close $handle or die "cannot close $path: $!\n";
    die "cannot read $path: $error\n" if !defined $text && $error;
    return $text // '';
}

sub remove_file ($path) {
    unlink $path or die "cannot remove $path: $!\n";
    return;
}

sub remove_dir ($path) {
    rmdir $path or die "cannot remove $path: $!\n";
    return;
}

sub reqnroll_template_installed ($root) {
    my $dotnet = require_command('dotnet');
    open my $saved_error, '>&', \*STDERR or die "cannot save stderr: $!\n";
    open STDERR, '>', File::Spec->devnull or die "cannot quiet dotnet: $!\n";
    my ($status, $error) = run_command(
        $root, $dotnet, 'dotnet', 'new', 'list', 'reqnroll-project',
    );
    open STDERR, '>&', $saved_error or die "cannot restore stderr: $!\n";
    die "dotnet new list could not start: $error\n" if $status == -1;
    die "dotnet new list stopped on signal " . ($status & 127) . "\n" if $status & 127;
    return $status == 0;
}

sub write_raw ($path, $text) {
    open my $handle, '>:raw', $path or die "cannot write $path: $!\n";
    print {$handle} $text or die "cannot write $path: $!\n";
    close $handle or die "cannot close $path: $!\n";
    return;
}

sub directory_entries ($root) {
    opendir my $handle, $root or die "cannot read $root: $!\n";
    my @entries = readdir $handle;
    closedir $handle or die "cannot close $root: $!\n";
    return @entries;
}

sub command_on_path ($name) {
    for my $directory (File::Spec->path()) {
        next if $directory eq '' || $directory eq '.';
        my $path = File::Spec->catfile($directory, $name);
        return $path if -f $path && -x $path;
    }
    return;
}

sub require_command ($name) {
    my $path = command_on_path($name);
    die "$name is not on PATH.\n" unless defined $path;
    return $path;
}

sub run_command ($root, $executable, @command) {
    my $previous = getcwd() // die "cannot read the working directory: $!\n";
    chdir $root or die "cannot enter $root: $!\n";
    my $status = system { $executable } @command;
    my $error = $!;
    chdir $previous or die "cannot return to $previous: $!\n";
    return ($status, $error);
}

sub command_runner () {
    my %executables;
    return sub ($root, @command) {
        my ($name) = @command;
        $executables{$name} //= require_command($name);
        my ($status, $error) = run_command($root, $executables{$name}, @command);
        return if $status == 0;
        my $shown = join(' ', @command);
        die "$shown could not start: $error\n" if $status == -1;
        die "$shown stopped on signal " . ($status & 127) . "\n" if $status & 127;
        die "$shown exited with status " . ($status >> 8) . "\n";
    };
}

sub inside_work_tree ($root, $git) {
    open my $saved_error, '>&', \*STDERR or die "cannot save stderr: $!\n";
    open STDERR, '>', File::Spec->devnull or die "cannot quiet git: $!\n";
    my $opened = open my $handle, '-|', $git, '-C', $root, 'rev-parse', '--is-inside-work-tree';
    my $open_error = $!;
    open STDERR, '>&', $saved_error or die "cannot restore stderr: $!\n";
    die "cannot run git: $open_error\n" unless $opened;
    my $line = <$handle>;
    my $read_error = $!;
    # A pipe's close reports the child's status in $?, including "not a repository".
    close $handle;
    my $status = $?;
    die "cannot read git output: $read_error\n" if !defined $line && $read_error;
    die "git stopped on signal " . ($status & 127) . "\n" if $status & 127;
    return 0 if $status != 0;
    chomp($line //= '');
    return $line eq 'true';
}

sub absolute_directory ($path) {
    return File::Spec->rel2abs($path);
}

sub prepare_directory ($path) {
    die "output directory is empty\n" if !defined $path || $path eq '';
    my $root = absolute_directory($path);
    die "$root is a file, not a directory\n" if -e $root && !-d $root;
    make_path($root);
    die "cannot create $root\n" unless -d $root;
    return $root;
}

sub success_message (%args) {
    my $name = $args{name};
    my $style = $args{style};
    my @commands = $style eq 'sprout'
        ? ("dotnet run --project tests/$name.Tests")
        : ('dotnet test');
    push @commands, "dotnet test tests/$name.Specs"
        if $args{reqnroll} && $style eq 'sprout';
    my $text = "Created $args{root}\n"
        . "Run the tests from that directory:\n\n";
    $text .= "  $_\n" for @commands;
    if ($args{reqnroll}) {
        $text .= "\nScenarios are in tests/$name.Specs, a C# project. "
            . "Step definitions are F#, in tests/$name.Bindings.\n";
    }
    return $text;
}

sub main (@arguments) {
    local $SIG{PIPE} = 'IGNORE';
    my $output;
    my $sprout = 0;
    my $reqnroll = 0;
    my $no_git = 0;
    my $help = 0;
    local @ARGV = @arguments;
    GetOptions(
        'output=s' => \$output,
        'sprout' => \$sprout,
        'reqnroll' => \$reqnroll,
        'no-git' => \$no_git,
        'help' => \$help,
    ) or do { print STDERR $USAGE or return 2; return 2 };
    if ($help) {
        print $USAGE or die "cannot write output: $!\n";
        return 0;
    }
    if (@ARGV != 1) {
        print STDERR $USAGE or return 2;
        return 2;
    }
    my $name = $ARGV[0];
    my $problem = name_problem($name);
    if (defined $problem) {
        print STDERR "$problem\n$USAGE" or return 2;
        return 2;
    }
    die "Run pitchfork as your normal user, not as root.\n" if $< == 0;

    my $root = prepare_directory($output // $name);
    my @entries = directory_entries($root);
    my @blocking = blocking_entries(@entries);
    if (@blocking) {
        print STDERR destination_message(@blocking) . "\n";
        return 1;
    }

    my $init_git = 0;
    if (!$no_git) {
        my $git = require_command('git');
        $init_git = !inside_work_tree($root, $git);
    }

    my $ok = eval {
        generate(
            root => $root,
            name => $name,
            entries => \@entries,
            style => ($sprout ? 'sprout' : 'expecto'),
            reqnroll => $reqnroll,
            init_git => $init_git,
            run => command_runner(),
            read => \&read_raw,
            write => \&write_raw,
            remove_file => \&remove_file,
            remove_dir => \&remove_dir,
            template_present => sub { reqnroll_template_installed($root) },
        );
        1;
    } or do {
        my $error = $@ || "unknown failure\n";
        print STDERR $error;
        return 1;
    };
    print success_message(
        name => $name,
        root => $root,
        style => ($sprout ? 'sprout' : 'expecto'),
        reqnroll => $reqnroll,
    ) or die "cannot write output: $!\n";
    return 0;
}

exit main(@ARGV) unless caller;
1;
