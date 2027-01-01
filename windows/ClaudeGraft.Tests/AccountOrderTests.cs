using System.Runtime.CompilerServices;
using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class AccountOrderTests
{
    private static readonly DateTimeOffset Now = new(2026, 11, 20, 12, 0, 0, TimeSpan.Zero);

    private static List<string> Ordered(List<string> placed, Dictionary<string, DateTimeOffset> resets, params string[] keys) =>
        AccountOrder.Order(keys, placed, k => resets.TryGetValue(k, out var r) ? r : null, k => k, Now);

    [Fact(DisplayName = "with no order set the account whose week ends soonest goes first and one with no reset goes last")]
    public void ByReset()
    {
        var resets = new Dictionary<string, DateTimeOffset> { ["a"] = Now.AddDays(3), ["b"] = Now.AddDays(1) };
        Assert.Equal(["b", "a", "c"], Ordered([], resets, "a", "c", "b"));
    }

    [Fact(DisplayName = "accounts somebody placed keep their places and the rest follow by reset")]
    public void PlacedFirst()
    {
        var resets = new Dictionary<string, DateTimeOffset> { ["a"] = Now.AddDays(1), ["b"] = Now.AddDays(3), ["c"] = Now.AddDays(2) };
        Assert.Equal(["b", "a", "c"], Ordered(["b"], resets, "a", "b", "c"));
    }

    [Fact(DisplayName = "an external borrower gets one switch point unless its allowance is already listed")]
    public void StandaloneBorrowers()
    {
        var sharing = new UsageSharing { Lenders = { ["pi"] = ["main"] } };
        var work = new BorrowerAccount("user", "work", null, null);
        var borrowers = new Dictionary<string, SharedUsage.Borrower>
        {
            ["cli"] = new(SharedUsage.Lending.Ready, work),
            ["pi"] = new(SharedUsage.Lending.Ready, work),
        };
        Assert.Equal("pi", Assert.Single(AccountOrder.StandaloneBorrowers(sharing, borrowers, ["user/home"])).Key);
        sharing.Lenders["cli"] = ["main"];
        Assert.Equal("cli", Assert.Single(AccountOrder.StandaloneBorrowers(sharing, borrowers, [])).Key);
        Assert.Empty(AccountOrder.StandaloneBorrowers(sharing, borrowers, ["user/work"]));
        Assert.Empty(AccountOrder.StandaloneBorrowers(sharing, null, []));
    }

    [Fact(DisplayName = "moving an account puts it at the place and shifts the others")]
    public void Moves()
    {
        Assert.Equal(["c", "a", "b"], AccountOrder.Moved(["a", "b", "c"], "c", 0));
        Assert.Equal(["b", "a", "c"], AccountOrder.Moved(["a", "b", "c"], "a", 1));
    }

    [Fact(DisplayName = "a move off either end leaves the order as it was")]
    public void MovesOffTheEnds()
    {
        Assert.Equal(["a", "b"], AccountOrder.Moved(["a", "b"], "a", -1));
        Assert.Equal(["a", "b"], AccountOrder.Moved(["a", "b"], "b", 2));
        Assert.Equal(["a", "b"], AccountOrder.Moved(["a", "b"], "x", 0));
    }

    [Fact(DisplayName = "a sharing pass shows the relay accounts' meters new figures and never builds them again")]
    public void KeepsMeters()
    {
        var page = AppSource("AccountsPage.xaml.cs");
        Assert.DoesNotContain("Sections.Children.Clear()", page);
        Assert.Contains("host.Meters.Show(figures, now)", page);
        Assert.Contains("UpdateLender(_drawn[index]", AppSource("CommandLinePage.xaml.cs"));
        Assert.Contains("Lenders[i].Take(lenders[i])", AppSource("ShortcutRow.cs"));
    }

    [Fact(DisplayName = "measuring the flyout's two groupings hides a relay account's card rather than making it again, and only moved figures sweep")]
    public void KeepsFlyoutCards()
    {
        var flyout = AppSource("FlyoutView.Accounts.cs");
        Assert.Contains("var cards = saved.Select(a =>", flyout);
        Assert.Contains("card.SetShown(alone);", flyout);
        Assert.Contains("was != (FiveHourValue, Week)) Pulse++;", flyout);
        Assert.Contains("Visibility=\"{x:Bind CardVisibility, Mode=OneWay}\"", AppSource("FlyoutView.xaml"));
    }

    [Fact(DisplayName = "the flyout opens on a relay account's saved figures and eases to a new height when figures land")]
    public void FlyoutUsesSavedFigures()
    {
        Assert.Contains("limits ??= Saved(card.AccountKey);", AppSource("FlyoutView.Accounts.cs"));
        var flyout = AppSource("FlyoutView.xaml.cs");
        Assert.Contains("Reshape(() => row.SetUsage(entry, Moved(row.ProfileDir, entry)));", flyout);
        Assert.Contains("Reshape(() => { if (OpenForUsage) UpdateGroups(); else ShowStandaloneQuietly(); });", flyout);
    }

    [Fact(DisplayName = "a redraw waits for a drag, a drop saves the order of the cards, and the menu still moves one without a pointer")]
    public void ReordersCards()
    {
        var page = AppSource("AccountsPage.xaml.cs");
        Assert.Contains("OrderList.DragItemsStarting += OrderDragStarting;", page);
        Assert.Contains("OrderList.DragItemsCompleted += OrderDragCompleted;", page);
        var draw = page[page.IndexOf("private void Draw()", StringComparison.Ordinal)..
            page.IndexOf("private DateTimeOffset? Reset", StringComparison.Ordinal)];
        Assert.Contains("if (_flyoutsOpen > 0 || _drag is not null) { _stale = true; return; }", draw);
        Assert.Contains("item.ContextFlyout = canReorder ? MoveMenu(key, place) : null;", draw);

        var completion = page[page.IndexOf("private void OrderDragCompleted", StringComparison.Ordinal)..
            page.IndexOf("private void ScrollAtEdge", StringComparison.Ordinal)];
        var start = 0;
        foreach (var step in new[]
        {
            "DispatcherQueue.TryEnqueue", "if (!ReferenceEquals(_drag, token)) return;",
            "OrderList.Items.Cast<ListViewItem>().Select(item => (string)item.Tag).ToList()",
            "_drag = null;", "if (!keys.SequenceEqual(_order)) Save(keys);",
        })
        {
            var at = completion.IndexOf(step, start, StringComparison.Ordinal);
            Assert.True(at >= 0, $"missing or out of order: {step}");
            start = at + step.Length;
        }

        var menu = page[page.IndexOf("private MenuFlyout MoveMenu", StringComparison.Ordinal)..
            page.IndexOf("private readonly Dictionary<string, ToggleSwitch>", StringComparison.Ordinal)];
        Assert.Contains("Item(L10n.Text(\"Use First\")", menu);
        Assert.Contains("Item(L10n.Text(\"Move Up\")", menu);
        Assert.Contains("Item(L10n.Text(\"Move Down\")", menu);
    }

    [Fact(DisplayName = "a removed account leaves every Claude's list and the order, and a Claude left with none has no list")]
    public void Removed()
    {
        var sharing = new UsageSharing
        {
            Order = ["a", "account:1", "b"],
            Lenders = new() { ["main"] = ["account:1", "a"], ["two"] = ["account:1"] },
        };
        var next = AccountOrder.Without(sharing, "account:1");
        Assert.Equal(["a", "b"], next.Order);
        Assert.Equal(["a"], Assert.Single(next.Lenders).Value);
    }

    [Fact(DisplayName = "the week line carries the time left, and just the week once the reset has passed")]
    public void WeekLine()
    {
        Assert.Equal("Week 20% (3d 23h 58m)", AccountOrder.WeekLine(20, Now.AddDays(3).AddHours(23).AddMinutes(58).AddSeconds(30), Now));
        Assert.Equal("Week 20%", AccountOrder.WeekLine(20, Now.AddMinutes(-1), Now));
        Assert.Equal("Week 20%", AccountOrder.WeekLine(20, null, Now));
    }

    private static string AppSource(string file, [CallerFilePath] string here = "") =>
        File.ReadAllText(Path.Combine(Path.GetDirectoryName(here)!, "..", "ClaudeGraft", file));
}
