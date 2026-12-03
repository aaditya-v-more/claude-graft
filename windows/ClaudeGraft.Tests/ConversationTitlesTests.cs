using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class ConversationTitlesTests
{
    [Fact]
    public void FollowsNewAndRenamedConversationsWithoutADesktopRecord()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var folder = root.CreateSubdirectory("project");
            var id = Guid.NewGuid().ToString();
            var path = Path.Combine(folder.FullName, id + ".jsonl");
            var titles = new ConversationTitles();
            Assert.Empty(titles.Read(root.FullName, [id]));
            File.WriteAllText(path, "{\"aiTitle\":\"First\"}\n");
            Assert.Equal("First", titles.Read(root.FullName, [id])[id]);
            File.AppendAllText(path, "{\"customTitle\":\"A \\\"quote\\\"\"}\n{\"aiTitle\":\"Later\"}\n{\"customTitle\":");
            Assert.Equal("A \"quote\"", titles.Read(root.FullName, [id])[id]);
            Assert.Empty(titles.Read(root.FullName, ["../project/" + id]));
            File.Delete(path);
            Assert.Empty(titles.Read(root.FullName, [id]));
        }
        finally { root.Delete(true); }
    }
}
