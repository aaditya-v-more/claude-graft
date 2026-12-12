using System.Text.Json;
using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

[Collection("GlobalState")]
public class ExternalBorrowersTests
{
    [Fact(DisplayName = "the CLI settings keep user values and refuse a competing proxy, including lower-case names")]
    public void Settings()
    {
        using var tmp = new TempDir();
        GraftPaths.ProfilesRootOverride = tmp.Path;
        try
        {
            var file = tmp.Write("settings.json", """{"hooks":{"mode":"\u0061"},"number":1e2,"env":{"OTHER":"written by the user"}}""");
            Assert.Equal(CommandLineEnvironment.Route.Waiting, CommandLineEnvironment.Settle(true, false, file).Route);
            Assert.Equal(CommandLineEnvironment.Route.On, CommandLineEnvironment.Settle(true, true, file).Route);
            Assert.Contains("1e2", File.ReadAllText(file));
            Assert.Contains("\\u0061", File.ReadAllText(file));
            var ca = JsonSerializer.Serialize(UsagePool.CertificateFile);
            File.WriteAllText(file, """{"env":{"https_proxy":"http://mine:1","NODE_EXTRA_CA_CERTS":""" + ca + """},"hooks":{}}""");
            Assert.Equal(PoolEnvironment.ProxyName, CommandLineEnvironment.Settle(true, true, file).Conflict);
            Assert.Contains("http://mine:1", File.ReadAllText(file));
            Assert.DoesNotContain(PoolEnvironment.CertificateName, File.ReadAllText(file));
            File.WriteAllText(file, """{"env":null}""");
            Assert.Equal(CommandLineEnvironment.Route.Unreadable, CommandLineEnvironment.Settle(true, true, file).Route);
            Assert.Equal("""{"env":null}""", File.ReadAllText(file));
        }
        finally { GraftPaths.ProfilesRootOverride = null; }
    }

    [Fact(DisplayName = "Pi's add-on is placed beside the global Anthropic package and removal preserves somebody else's file")]
    public void PiExtension()
    {
        using var tmp = new TempDir();
        GraftPaths.ProfilesRootOverride = tmp.Path;
        try
        {
            Assert.Equal(PiHarness.Route.NeedsAuth, PiHarness.Settle(true, true, tmp.Path));
            _ = tmp.Write("settings.json", """{"packages":[{"source":"npm:@gotgenes/pi-anthropic-auth@1.0"}]}""");
            Assert.Equal(PiHarness.Route.On, PiHarness.Settle(true, true, tmp.Path));
            var path = Path.Combine(tmp.Path, "extensions", "claude-graft.ts");
            Assert.Contains("ClaudeGraft.Relay.", File.ReadAllText(path));
            Assert.NotNull(PiHarness.Proof(new string('a', 64)));
            Assert.NotEqual(PiHarness.Proof(new string('a', 64)), PiHarness.Proof(new string('b', 64)));
            Assert.True(PiHarness.RemoveAddOn(tmp.Path));
            File.WriteAllText(path, "// Personal extension");
            Assert.Equal(PiHarness.Route.Unwritable, PiHarness.Settle(true, true, tmp.Path));
            Assert.False(PiHarness.RemoveAddOn(tmp.Path));
            Assert.Equal("// Personal extension", File.ReadAllText(path));
        }
        finally { GraftPaths.ProfilesRootOverride = null; }
    }

    [Fact(DisplayName = "reinstalling or removing Pi's add-on leaves a link to another copy in place")]
    public void LinkedPiExtension()
    {
        using var tmp = new TempDir();
        GraftPaths.ProfilesRootOverride = tmp.Path;
        try
        {
            _ = tmp.Write("settings.json", """{"packages":["npm:@gotgenes/pi-anthropic-auth"]}""");
            var target = tmp.Write("other.ts", "// Claude Graft for Pi.\n// Local copy");
            var path = Path.Combine(tmp.Dir("extensions"), "claude-graft.ts");
            try { File.CreateSymbolicLink(path, target); }
            catch (UnauthorizedAccessException) { return; }
            catch (IOException e) when ((e.HResult & 0xffff) == 1314) { return; }
            Assert.False(PiHarness.RemoveAddOn(tmp.Path));
            Assert.Equal(PiHarness.Route.Unwritable, PiHarness.Settle(true, true, tmp.Path));
            Assert.True(Fs.IsReparsePoint(path));
            Assert.Equal("// Claude Graft for Pi.\n// Local copy", File.ReadAllText(target));
            File.Delete(target);
            Assert.Equal(PiHarness.Route.Unwritable, PiHarness.Settle(true, true, tmp.Path));
            Assert.True(Fs.IsReparsePoint(path));
        }
        finally { GraftPaths.ProfilesRootOverride = null; }
    }

    [Fact(DisplayName = "Pi's transcript names follow renames, incomplete writes and deletion")]
    public void PiNames()
    {
        using var tmp = new TempDir();
        var file = tmp.Write("workspace/timestamp_a-1.jsonl",
            """{"type":"message","message":{"role":"user","content":[{"type":"text","text":"first words"}]}}""" + "\n");
        var titles = new PiSessionTitles();
        Assert.Equal("first words", titles.Read(tmp.Path, ["a-1"])["a-1"].Title);
        File.AppendAllText(file, """{"type":"session_info","name":"new title"}""");
        Assert.Equal("first words", titles.Read(tmp.Path, ["a-1"])["a-1"].Title);
        File.AppendAllText(file, "\n");
        Assert.Equal("new title", titles.Read(tmp.Path, ["a-1"])["a-1"].Title);
        File.Delete(file);
        Assert.True(titles.Read(tmp.Path, ["a-1"])["a-1"].Archived);
    }

    [Fact(DisplayName = "CLI and Pi borrow only on their own routes, even when all clients use the same token")]
    public void ExternalIdentity()
    {
        var state = new PoolState();
        var identify = new[] { PoolRequest.Digest("fixture-token") };
        state.Configure(new PoolConfiguration
        {
            Enabled = true,
            Members = [
                new() { Id = UsageSharing.CliKey, Identify = identify },
                new() { Id = UsageSharing.PiKey, Identify = identify },
                new() { Id = UsageSharing.MainKey, Identify = identify },
            ],
        });
        Assert.Equal(UsageSharing.MainKey, state.MemberFor("fixture-token"));
        Assert.Equal(UsageSharing.CliKey, state.MemberFor("fixture-token", external: UsageSharing.CliKey));
        Assert.Equal(UsageSharing.PiKey, state.MemberFor("fixture-token", external: UsageSharing.PiKey));
        Assert.Null(state.MemberFor("other", external: UsageSharing.PiKey));
    }
}
