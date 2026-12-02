using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class PiHarnessTests
{
    [Fact]
    public void PiCountsAsInstalledOnlyWhileItsCommandIsOnThePath()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        try
        {
            Assert.False(PiHarness.OnPath("pi", folder));
            File.WriteAllText(Path.Combine(folder, "pi.cmd"), "");
            Assert.True(PiHarness.OnPath("pi", "relative;" + "\"" + folder + "\""));
            Assert.False(PiHarness.OnPath("pi", null, ""));
        }
        finally { Directory.Delete(folder, true); }
    }
}
