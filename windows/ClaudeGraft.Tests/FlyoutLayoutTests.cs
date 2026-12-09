using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class FlyoutLayoutTests
{
    private static readonly JsonSerializerOptions Options = new() { Converters = { new JsonStringEnumConverter() } };

    [Fact(DisplayName = "a settings file from before the flyout layout opens comfortable, and a chosen compact layout survives saving")]
    public void Defaults()
    {
        Assert.Equal(FlyoutLayout.Comfortable, JsonSerializer.Deserialize<GraftSettings>("""{"taskbarStrip":true}""", Options)!.FlyoutLayout);
        var chosen = JsonSerializer.Deserialize<GraftSettings>(JsonSerializer.Serialize(new GraftSettings { FlyoutLayout = FlyoutLayout.Compact }, Options), Options)!;
        Assert.Equal(FlyoutLayout.Compact, chosen.FlyoutLayout);
    }

    [Fact(DisplayName = "the layout is saved from Settings, counts as a change, and redraws an open flyout")]
    public void Wired()
    {
        string Read(string file) => File.ReadAllText(Path.Combine(WindowsRoot(), "ClaudeGraft", file));
        Assert.Contains("FlyoutLayout = (FlyoutLayout)", Read("SettingsPage.xaml.cs"));
        var app = Read("App.xaml.cs");
        Assert.Contains("updated.FlyoutLayout == Settings.FlyoutLayout", app);
        Assert.Contains("FlyoutLayoutChanged?.Invoke()", app);
        Assert.Contains("App.FlyoutLayoutChanged", Read("FlyoutView.xaml.cs"));
    }

    private static string WindowsRoot([CallerFilePath] string here = "") =>
        Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, ".."));
}
