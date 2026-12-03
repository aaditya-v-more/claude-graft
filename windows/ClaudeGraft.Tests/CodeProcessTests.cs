using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class CodeProcessTests
{
    [Theory(DisplayName = "a Code binary under Desktop's claude-code folder is Desktop's, with or without a hash folder below the version")]
    [InlineData(@"C:\Users\Someone\AppData\Roaming\Claude\claude-code\2.1.334\claude.exe")]
    [InlineData(@"C:\Users\Someone\AppData\Roaming\Claude\claude-code\2.1.334\1e0f0968ccce\claude.exe")]
    public void DesktopCode(string path) => Assert.Equal(CodeProcess.Kind.Desktop, CodeProcess.FromPath(path));

    [Theory(DisplayName = "a claude.exe outside Desktop's folders is the command line's, and other programs are neither")]
    [InlineData(@"C:\Users\Someone\.local\bin\claude.exe", CodeProcess.Kind.Cli)]
    [InlineData(@"C:\Users\Someone\.local\share\claude\versions\2.1.334\claude.exe", CodeProcess.Kind.Cli)]
    [InlineData(@"C:\Users\Someone\AppData\Roaming\Claude\claude-code\notes\claude.exe", CodeProcess.Kind.Cli)]
    [InlineData(@"C:\Tools\node.exe", CodeProcess.Kind.Other)]
    public void Elsewhere(string path, CodeProcess.Kind kind) => Assert.Equal(kind, CodeProcess.FromPath(path));
}
