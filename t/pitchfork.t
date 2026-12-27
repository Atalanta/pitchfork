use v5.34;
use strict;
use warnings;
use feature 'signatures';
no warnings 'experimental::signatures';

use Cwd qw(getcwd);
use File::Path qw(make_path remove_tree);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin qw($RealBin);
use IPC::Open3;
use Symbol qw(gensym);
use Test::More;

my $SCRIPT = File::Spec->catfile($RealBin, '..', 'pitchfork.pl');
require $SCRIPT;

my $SDK_FSPROJ = <<'XML';
<Project Sdk="Microsoft.NET.Sdk">

  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>

  <ItemGroup>
    <Compile Include="Program.fs" />
  </ItemGroup>

</Project>
XML

sub capture (@command) {
    my $stderr = gensym;
    my $pid = open3(my $stdin, my $stdout, $stderr, @command);
    close $stdin or die "cannot close stdin: $!\n";
    my $out = do { local $/; <$stdout> };
    my $err = do { local $/; <$stderr> };
    waitpid $pid, 0;
    my $status = $?;
    die "pitchfork stopped on signal " . ($status & 127) . "\n" if $status & 127;
    return ($status >> 8, $out // '', $err // '');
}

sub write_file ($path, $text) {
    open my $handle, '>:raw', $path or die "cannot write $path: $!\n";
    print {$handle} $text or die "cannot write $path: $!\n";
    close $handle or die "cannot close $path: $!\n";
    return;
}

sub read_file ($path) {
    open my $handle, '<:raw', $path or die "cannot read $path: $!\n";
    my $text = do { local $/; <$handle> };
    close $handle or die "cannot close $path: $!\n";
    return $text // '';
}

sub write_fake_dotnet ($directory) {
    my $path = File::Spec->catfile($directory, 'dotnet');
    write_file($path, <<'PERL');
#!/usr/bin/env perl
use v5.34;
use strict;
use warnings;
use Cwd qw(getcwd);
use File::Path qw(make_path);

my $log = $ENV{PITCHFORK_DOTNET_LOG} or die "PITCHFORK_DOTNET_LOG is unset\n";
open my $out, '>>:raw', $log or die "cannot write $log: $!\n";
print {$out} join("\0", getcwd(), @ARGV), "\n" or die "cannot write $log: $!\n";
close $out or die "cannot close $log: $!\n";
exit 3 if $ENV{PITCHFORK_DOTNET_FAIL};

sub argument_after {
    my ($flag) = @_;
    for (my $index = 0; $index < @ARGV; $index++) {
        return $ARGV[$index + 1] if $ARGV[$index] eq $flag;
    }
    die "fake dotnet: missing $flag\n";
}

sub write_file {
    my ($path, $text) = @_;
    open my $handle, '>:raw', $path or die "cannot write $path: $!\n";
    print {$handle} $text or die "cannot write $path: $!\n";
    close $handle or die "cannot close $path: $!\n";
}

sub fsproj {
    return "\xEF\xBB\xBF" . <<'XML';
<Project Sdk="Microsoft.NET.Sdk">

  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>

  <ItemGroup>
    <Compile Include="Program.fs" />
  </ItemGroup>

</Project>
XML
}

sub project_file {
    my ($project) = @_;
    opendir my $handle, $project or die "cannot read $project: $!\n";
    my @files = grep { /\.(?:fs|cs)proj\z/ } readdir $handle;
    closedir $handle or die "cannot close $project: $!\n";
    die "expected one fsproj in $project\n" unless @files == 1;
    return "$project/$files[0]";
}

sub append_item {
    my ($project, $line) = @_;
    my $path = project_file($project);
    open my $handle, '<:raw', $path or die "cannot read $path: $!\n";
    my $text = do { local $/; <$handle> };
    close $handle or die "cannot close $path: $!\n";
    $text =~ s{</Project>\n?\z}{  <ItemGroup>\n$line\n  </ItemGroup>\n</Project>\n}
        or die "fake dotnet: no project end in $path\n";
    write_file($path, $text);
}

my $action = $ARGV[0] // '';
if ($action eq 'new' && ($ARGV[1] // '') eq 'sln') {
    write_file(argument_after('-n') . '.slnx', "<Solution>\n</Solution>\n");
} elsif ($action eq 'new' && ($ARGV[1] // '') eq 'console') {
    my $output = argument_after('-o');
    my $name = argument_after('-n');
    make_path($output);
    write_file("$output/$name.fsproj", fsproj());
    write_file("$output/Program.fs", "printfn \"Hello from F#\"\n");
    make_path("$output/obj");
    write_file("$output/obj/project.assets.json", '{"FSharp.Core/10.1.401": {}}\n');
} elsif ($action eq 'new' && ($ARGV[1] // '') eq 'gitignore') {
    write_file('.gitignore', "# generated\n");
} elsif ($action eq 'new' && ($ARGV[1] // '') eq 'list') {
    exit 1 if $ENV{PITCHFORK_REQNROLL_MISSING};
    exit 0;
} elsif ($action eq 'new' && ($ARGV[1] // '') eq 'install') {
    exit 0;
} elsif ($action eq 'new' && ($ARGV[1] // '') eq 'classlib') {
    my $output = argument_after('-o');
    my $name = argument_after('-n');
    make_path($output);
    write_file("$output/$name.fsproj", <<"XML");
<Project Sdk="Microsoft.NET.Sdk">

  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>

  <ItemGroup>
    <Compile Include="Library.fs" />
  </ItemGroup>

</Project>
XML
    write_file("$output/Library.fs", "module Library\n");
} elsif ($action eq 'new' && ($ARGV[1] // '') eq 'reqnroll-project') {
    my $output = argument_after('-o');
    my $name = argument_after('-n');
    make_path("$output/Features");
    make_path("$output/StepDefinitions");
    write_file("$output/$name.csproj", "<Project Sdk=\"Microsoft.NET.Sdk\">\n</Project>\n");
    write_file("$output/Features/Calculator.feature", "Feature: Calculator\n");
    write_file("$output/StepDefinitions/CalculatorStepDefinitions.cs", "class Calculator {}\n");
} elsif ($action eq 'sln') {
    exit 0;
} elsif ($action eq 'add' && ($ARGV[2] // '') eq 'package') {
    append_item($ARGV[1], qq{    <PackageReference Include="$ARGV[3]" Version="0.0.0" />});
    if (($ARGV[3] // '') eq 'dlidstrom.Sprout') {
        my $cache = $ENV{NUGET_PACKAGES} or die "NUGET_PACKAGES is unset\n";
        make_path("$cache/dlidstrom.sprout/0.0.0");
        write_file("$cache/dlidstrom.sprout/0.0.0/dlidstrom.sprout.nuspec",
            '<dependency id="FSharp.Core" version="11.0.102" />\n');
    }
} elsif ($action eq 'add' && ($ARGV[2] // '') eq 'reference') {
    append_item($ARGV[1], qq{    <ProjectReference Include="$ARGV[3]" />});
} else {
    die "fake dotnet: cannot handle @ARGV\n";
}
exit 0;
PERL
    chmod 0755, $path or die "cannot mark $path executable: $!\n";
    return $path;
}

sub git_line ($command, @rest) {
    my $directory = pop @rest;
    open my $handle, '-|', 'git', '-C', $directory, $command, @rest
        or die "cannot run git: $!\n";
    my $line = <$handle>;
    close $handle;
    my $status = $?;
    die "git failed in $directory\n" if $status != 0;
    chomp($line //= '');
    return $line;
}

sub logged_commands ($log) {
    return () unless -f $log;
    open my $handle, '<:raw', $log or die "cannot read $log: $!\n";
    my @lines = <$handle>;
    close $handle or die "cannot close $log: $!\n";
    my @commands;
    for my $line (@lines) {
        chomp $line;
        my ($cwd, @argv) = split /\0/, $line;
        push @commands, { cwd => $cwd, argv => \@argv };
    }
    return @commands;
}

sub run_pitchfork (%args) {
    my $bin = $args{bin};
    my $log = $args{log};
    my $nuget = $args{nuget} // $bin;
    local $ENV{PATH} = "$bin:$ENV{PATH}";
    local $ENV{PITCHFORK_DOTNET_LOG} = $log;
    local $ENV{PITCHFORK_DOTNET_FAIL} = $args{fail} ? '1' : '';
    local $ENV{PITCHFORK_REQNROLL_MISSING} = $args{missing} ? '1' : '';
    local $ENV{NUGET_PACKAGES} = File::Spec->catdir($nuget, 'packages');
    return capture($^X, $SCRIPT, @{ $args{args} });
}

sub workspace () {
    my $root = tempdir('pitchfork-XXXX', CLEANUP => 1, DIR => '/tmp/opencode');
    my $bin = File::Spec->catdir($root, 'bin');
    make_path($bin);
    write_fake_dotnet($bin);
    my $log = File::Spec->catfile($root, 'dotnet.log');
    return ($root, $bin, $log, $root);
}

is(name_problem('MyApp'), undef, 'MyApp is a project name');
is(name_problem('Sns_Lisp'), undef, 'an underscore is a project name');
like(name_problem('sns-lisp'), qr/not an F# project name/, 'a hyphen is rejected');
like(name_problem('MyApp;rm'), qr/not an F# project name/, 'a shell metacharacter is rejected');
like(name_problem('../MyApp'), qr/not an F# project name/, 'a path is rejected');
like(name_problem(''), qr/missing project name/, 'an empty name is rejected');

is_deeply([blocking_entries('.', '..')], [], 'an empty directory is usable');
is_deeply([blocking_entries('.', '..', '.git')], [], 'an existing repository is usable');
is_deeply(
    [blocking_entries('.', '..', '.git', 'README.md', 'src')],
    ['README.md', 'src'],
    'other entries block creation',
);

my @commands = commands_for(name => 'MyApp', style => 'expecto');
is($commands[1][4], 'F#', 'F# is its own argument, not a shell comment');
is_deeply(
    [map { $_->[0] . ' ' . join(' ', @{$_}[1 .. 3]) } @commands],
    [
        'dotnet new sln -n',
        'dotnet new console -lang',
        'dotnet new console -lang',
        'dotnet sln add src/MyApp/MyApp.fsproj',
        'dotnet add tests/MyApp.Tests package',
        'dotnet add tests/MyApp.Tests reference',
        'dotnet new gitignore --no-update-check',
    ],
    'the default dance is the Expecto how-to',
);
my $has_adapter = grep { ($_->[4] // '') eq 'Microsoft.NET.Test.Sdk' } @commands;
ok(!$has_adapter, 'the adapter is added after the project file is edited');
is($commands[4][4], 'Expecto', 'the default package is Expecto');
my @sprout_commands = commands_for(name => 'MyApp', style => 'sprout');
is($sprout_commands[4][4], 'dlidstrom.Sprout', 'sprout selects the Sprout package');
is(reqnroll_framework_problem('net10.0'), undef, 'net10.0 is a Reqnroll framework');
like(
    reqnroll_framework_problem('net11.0'),
    qr/has no net11\.0/,
    'an unsupported framework is named',
);

my @with_adapter = adapter_commands('MyApp');
ok(
    (grep { $_->[4] && $_->[4] eq 'YoloDev.Expecto.TestSdk' } @with_adapter),
    'dotnet test asks for the Expecto adapter',
);

my $ordered = order_test_sources("\xEF\xBB\xBF$SDK_FSPROJ");
like($ordered, qr/\A\xEF\xBB\xBF/, 'the project file keeps its byte order mark');
like(
    $ordered,
    qr/Include="Tests\.fs" \/>\n    <Compile Include="Program\.fs"/,
    'Tests.fs is listed before Program.fs',
);
my $failed;
eval { order_test_sources('<Project></Project>'); 1 }
    or do { $failed = $@ || 'failed' };
like($failed, qr/does not list Program\.fs once/, 'a project without Program.fs is refused');

my $two_groups = "<PropertyGroup>\n    <OutputType>Exe</OutputType>\n  </PropertyGroup>\n<PropertyGroup>\n    <Other>1</Other>\n  </PropertyGroup>\n";
my $disabled = disable_generated_program($two_groups);
is(scalar(() = $disabled =~ /<GenerateProgramFile>/g), 1, 'only the first property group is changed');
like($disabled, qr/GenerateProgramFile>false<.*<PropertyGroup>/s, 'the setting is in the first group');

my ($scratch, $bin, $log) = workspace();
my $created = File::Spec->catdir($scratch, 'MyApp');
my ($status, $stdout, $stderr) = run_pitchfork(
    bin => $bin,
    log => $log,
    args => ['MyApp', '--output', $created],
);
is($status, 0, 'a new solution exits 0') or diag($stderr);
like($stdout, qr/Created \Q$created\E/, 'success names the directory');
like($stdout, qr/^  dotnet test$/m, 'success tells how to run the tests with dotnet test');
unlike($stdout, qr/dotnet run/, 'the default project does not need dotnet run');
ok(-f File::Spec->catfile($created, 'MyApp.slnx'), 'the solution file exists');
is(
    read_file(File::Spec->catfile($created, 'tests', 'MyApp.Tests', 'Tests.fs')),
    tests_source(),
    'Tests.fs is the smoke test from the how-to',
);
is(
    read_file(File::Spec->catfile($created, 'tests', 'MyApp.Tests', 'Program.fs')),
    test_program_source(),
    'Program.fs runs Expecto',
);
my $fsproj = read_file(File::Spec->catfile($created, 'tests', 'MyApp.Tests', 'MyApp.Tests.fsproj'));
like($fsproj, qr/Include="Expecto"/, 'the Expecto reference survives the rewrite');
like($fsproj, qr/ProjectReference Include="src\/MyApp\/MyApp\.fsproj"/, 'the project reference survives');
like($fsproj, qr/\A\xEF\xBB\xBF/, 'the rewritten project keeps the byte order mark');
like($fsproj, qr/<GenerateProgramFile>false<\/GenerateProgramFile>/, 'program generation is disabled');
like($fsproj, qr/YoloDev\.Expecto\.TestSdk/, 'the adapter package is recorded');
ok(-d File::Spec->catdir($created, '.git'), 'a new directory is a git repository');
my $branch = git_line('symbolic-ref', '--short', 'HEAD', $created);
is($branch, 'main', 'the new repository is on main');

my @logged = logged_commands($log);
is(scalar @logged, 9, 'dotnet was invoked for each step');
ok((grep { $_->{cwd} eq $created } @logged) == @logged, 'dotnet ran in the new directory');
is($logged[1]{argv}[3], 'F#', 'the recorded console command received F# as one argument');

my ($dirty_root, $dirty_bin, $dirty_log) = workspace();
my $dirty = File::Spec->catdir($dirty_root, 'occupied');
make_path($dirty);
write_file(File::Spec->catfile($dirty, 'README.md'), "notes\n");
my ($dirty_status, $dirty_out, $dirty_err) = run_pitchfork(
    bin => $dirty_bin,
    log => $dirty_log,
    args => ['MyApp', '--output', $dirty],
);
is($dirty_status, 1, 'an occupied directory is refused');
like($dirty_err, qr/destination already has: README\.md/, 'the refusal names the existing file');
my @dirty_commands = logged_commands($dirty_log);
is(scalar @dirty_commands, 0, 'dotnet is not run when the directory is occupied');
is($dirty_out, '', 'a refusal prints nothing on standard output');

my ($bad_status, $bad_out, $bad_err) = run_pitchfork(
    bin => $bin,
    log => File::Spec->catfile($scratch, 'unused.log'),
    args => ['MyApp;rm -rf /', '--output', File::Spec->catdir($scratch, 'nope')],
);
is($bad_status, 2, 'a name that is not an identifier is a usage error');
like($bad_err, qr/not an F# project name/, 'the usage error explains the name');
ok(!-e File::Spec->catdir($scratch, 'nope'), 'a rejected name creates nothing');

my ($fail_root, $fail_bin, $fail_log) = workspace();
my $fail_dir = File::Spec->catdir($fail_root, 'Failed');
my ($fail_status, $fail_out, $fail_err) = run_pitchfork(
    bin => $fail_bin,
    log => $fail_log,
    fail => 1,
    args => ['Failed', '--output', $fail_dir, '--no-git'],
);
is($fail_status, 1, 'a failed dotnet command fails the generator');
like($fail_err, qr/exited with status 3/, 'the failure reports the dotnet status');
ok(!-d File::Spec->catdir($fail_dir, '.git'), 'a failed command does not initialise git');

my ($repo_root, $repo_bin, $repo_log) = workspace();
my $parent = File::Spec->catdir($repo_root, 'parent');
make_path($parent);
system('git', '-C', $parent, 'init', '-q', '-b', 'main') == 0
    or die "cannot initialise the parent repository\n";
my $child = File::Spec->catdir($parent, 'Child');
my ($child_status, $child_out, $child_err) = run_pitchfork(
    bin => $repo_bin,
    log => $repo_log,
    args => ['Child', '--output', $child],
);
is($child_status, 0, 'a directory inside a repository still succeeds') or diag($child_err);
ok(!-e File::Spec->catfile($child, '.git'), 'an existing work tree does not gain a nested repository');
like($child_out, qr/^  dotnet test$/m, 'a nested directory still reports dotnet test');

my ($sprout_root, $sprout_bin, $sprout_log) = workspace();
my $sprout_dir = File::Spec->catdir($sprout_root, 'Sprouted');
my ($sprout_status, $sprout_out, $sprout_err) = run_pitchfork(
    bin => $sprout_bin,
    log => $sprout_log,
    args => ['Sprouted', '--output', $sprout_dir, '--sprout', '--no-git'],
);
is($sprout_status, 0, 'sprout exits 0') or diag($sprout_err);
like($sprout_out, qr/dotnet run --project tests\/Sprouted\.Tests/, 'sprout is run with dotnet run');
unlike($sprout_out, qr/dotnet test/, 'sprout does not claim that dotnet test runs it');
ok(!-d File::Spec->catdir($sprout_dir, '.git'), '--no-git skips repository creation');
my $sprout_program = read_file(File::Spec->catfile($sprout_dir, 'tests', 'Sprouted.Tests', 'Program.fs'));
like($sprout_program, qr/runTestSuite/, 'sprout has an entry point that runs the suite');
like($sprout_program, qr/shouldEqual/, 'the smoke test uses Sprout assertions');
my $sprout_project = read_file(File::Spec->catfile($sprout_dir, 'tests', 'Sprouted.Tests', 'Sprouted.Tests.fsproj'));
like($sprout_project, qr/dlidstrom\.Sprout/, 'the Sprout package is recorded');
unlike($sprout_project, qr/Expecto/, 'sprout does not also add Expecto');
like($sprout_project, qr/Update="FSharp\.Core" Version="11\.0\.102"/,
    'sprout pins the FSharp.Core version its package requires');
my @sprout_logged = logged_commands($sprout_log);
my $sprout_adapter = grep { join(' ', @{ $_->{argv} }) =~ /YoloDev\.Expecto\.TestSdk/ } @sprout_logged;
ok(!$sprout_adapter, 'sprout does not add the Expecto adapter');

my ($spec_root, $spec_bin, $spec_log) = workspace();
my $spec_dir = File::Spec->catdir($spec_root, 'Specified');
my ($spec_status, $spec_out, $spec_err) = run_pitchfork(
    bin => $spec_bin,
    log => $spec_log,
    args => ['Specified', '--output', $spec_dir, '--sprout', '--reqnroll', '--no-git'],
);
is($spec_status, 0, 'sprout and reqnroll together exit 0') or diag($spec_err);
like($spec_out, qr/dotnet run --project tests\/Specified\.Tests/, 'the unit tests still use dotnet run');
like($spec_out, qr/dotnet test tests\/Specified\.Specs/, 'the scenarios use dotnet test');
like($spec_out, qr/C# project/, 'success says the feature project is C#');
ok(!-e File::Spec->catfile($spec_dir, 'tests', 'Specified.Specs', 'Features', 'Calculator.feature'),
    'the template calculator feature is removed');
ok(!-d File::Spec->catdir($spec_dir, 'tests', 'Specified.Specs', 'StepDefinitions'),
    'the C# step directory is removed');
is(
    read_file(File::Spec->catfile($spec_dir, 'tests', 'Specified.Specs', 'Features', 'Smoke.feature')),
    smoke_feature('Specified'),
    'the smoke feature replaces the calculator sample',
);
like(
    read_file(File::Spec->catfile($spec_dir, 'tests', 'Specified.Specs', 'reqnroll.json')),
    qr/"assembly": "Specified\.Bindings"/,
    'the specs project is told to load the F# bindings',
);
like(
    read_file(File::Spec->catfile($spec_dir, 'tests', 'Specified.Bindings', 'Specified.Bindings.fsproj')),
    qr/Include="Steps\.fs"/,
    'the bindings project compiles Steps.fs',
);
ok(!-e File::Spec->catfile($spec_dir, 'tests', 'Specified.Bindings', 'Library.fs'),
    'the class library sample is removed');
my @spec_logged = logged_commands($spec_log);
ok(
    (grep { join(' ', @{ $_->{argv} }) =~ /reqnroll-project/ && join(' ', @{ $_->{argv} }) =~ /-f net10\.0/ } @spec_logged),
    'the specs project uses the application framework',
);
my $reinstalled = grep { join(' ', @{ $_->{argv} }) =~ /new install/ } @spec_logged;
ok(!$reinstalled, 'an installed template is not installed again');

my ($missing_root, $missing_bin, $missing_log) = workspace();
my $missing_dir = File::Spec->catdir($missing_root, 'Missing');
my ($missing_status, $missing_out, $missing_err) = run_pitchfork(
    bin => $missing_bin,
    log => $missing_log,
    missing => 1,
    args => ['Missing', '--output', $missing_dir, '--reqnroll', '--no-git'],
);
is($missing_status, 0, 'a missing Reqnroll template is installed') or diag($missing_err);
my @missing_logged = logged_commands($missing_log);
ok(
    (grep { join(' ', @{ $_->{argv} }) =~ /new install Reqnroll\.Templates\.DotNet/ } @missing_logged),
    'the generator installs the Reqnroll template when it is absent',
);

my $planted = File::Spec->catdir($scratch, 'planted');
make_path($planted);
write_file(File::Spec->catfile($planted, 'dotnet'), "#!/bin/sh\ntouch '$planted/ran'\n");
chmod 0755, File::Spec->catfile($planted, 'dotnet')
    or die "cannot mark the planted dotnet executable: $!\n";
my $previous = getcwd();
chdir $planted or die "cannot enter $planted: $!\n";
local $ENV{PATH} = ".:/usr/bin:/bin";
local $ENV{PITCHFORK_DOTNET_LOG} = '';
my ($planted_status, $planted_out, $planted_err) = capture(
    $^X, $SCRIPT, 'Planted', '--output', File::Spec->catdir($planted, 'out'), '--no-git',
);
chdir $previous or die "cannot return to $previous: $!\n";
is($planted_status, 1, 'a dotnet found only through a relative PATH entry is refused');
like($planted_err, qr/dotnet is not on PATH/, 'the refusal says dotnet is missing');
ok(!-e File::Spec->catfile($planted, 'ran'), 'the planted dotnet was not run');

my ($help_status, $help_out, $help_err) = capture($^X, $SCRIPT, '--help');
is($help_status, 0, '--help exits 0');
like($help_out, qr/usage: pitchfork\.pl/, '--help prints the usage');
is($help_err, '', '--help does not write to standard error');

done_testing();
