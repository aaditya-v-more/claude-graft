using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class DictationTests
{
    [Fact(DisplayName = "stray taps and modifier chords never commit, and a click after holding leaves the microphone on")]
    public void KeyboardGestures()
    {
        var gesture = new DictationGesture();
        Assert.Equal([DictationGesture.Action.Begin], gesture.Press(100));
        Assert.Empty(gesture.Release(220));
        Assert.Equal([DictationGesture.Action.CancelTap], gesture.Tick(621));
        gesture.Press(1000);
        Assert.Equal([DictationGesture.Action.CancelChord], gesture.Other(escape: false));
        Assert.Empty(gesture.Tick(1500));
        Assert.Empty(gesture.Release(1600));
        gesture.Press(2000);
        Assert.Equal([DictationGesture.Action.Commit], gesture.Tick(2300));
        Assert.Empty(gesture.Click());
        Assert.Equal([DictationGesture.Action.Finish], gesture.Release(2400));
    }

    [Fact(DisplayName = "double taps lock dictation and Escape discards it with the key released")]
    public void HandsFree()
    {
        var gesture = new DictationGesture();
        gesture.Press(0);
        gesture.Release(40);
        Assert.Equal([DictationGesture.Action.Commit, DictationGesture.Action.HandsFree], gesture.Press(180));
        gesture.Release(230);
        Assert.True(gesture.HandsFree);
        Assert.Empty(gesture.Other(escape: false));
        Assert.Equal([DictationGesture.Action.CancelEscape], gesture.Other(escape: true));
        Assert.False(gesture.HandsFree);
    }

    [Fact(DisplayName = "corrected utterances replace guesses and result text never includes a newline")]
    public void TranscriptAndWire()
    {
        var transcript = new DictationTranscript();
        transcript.Take(DictationWire.Read("""{"type":"TranscriptInterim","data":"the quack"}"""u8.ToArray()));
        transcript.Take(DictationWire.Read("""{"type":"TranscriptText","data":"The quick fox."}"""u8.ToArray()));
        transcript.Take(DictationWire.Read("""{"type":"TranscriptEndpoint"}"""u8.ToArray()));
        transcript.Take(DictationWire.Read("""{"type":"TranscriptInterim","data":"The quick fox.\n Then it jumped."}"""u8.ToArray()));
        Assert.Equal("The quick fox. Then it jumped.", transcript.Spoken);
        Assert.Equal(" answer", DictationTranscript.Insertion("answer", "Previous", false));
        Assert.Equal("answer", DictationTranscript.Insertion("answer", "Previous(", true));
        Assert.Equal(DictationWire.Kind.Refused, DictationWire.Read(
            """{"type":"error","error":{"details":{"error_code":"account_session_invalid"}}}"""u8.ToArray()).Kind);
        Assert.Equal("api.anthropic.com", DictationWire.Address("ru-RU").Host);
        Assert.EndsWith("&language=ru", DictationWire.Address("ru-RU").Query);
    }

    [Fact(DisplayName = "an interrupted transcript is recovered once and turning history off deletes every record")]
    public void History()
    {
        using var tmp = new TempDir();
        var entry = new DictationHistory.Entry(Guid.NewGuid(), DateTimeOffset.UtcNow, "Partial words");
        new DictationHistory(tmp.Path, 10).Draft(entry, 10);
        var recovered = new DictationHistory(tmp.Path, 10);
        Assert.Equal(entry, Assert.Single(recovered.Entries));
        recovered.Finish(entry with { Words = "Corrected words." }, entry.Id, 10);
        var corrected = new DictationHistory(tmp.Path, 10);
        Assert.Equal("Corrected words.", Assert.Single(corrected.Entries).Words);
        corrected.Draft(entry with { Id = Guid.NewGuid() }, 10);
        corrected.Keep(0);
        Assert.Empty(Directory.EnumerateFiles(tmp.Path));
        Assert.Empty(new DictationHistory(tmp.Path, 10).Entries);
    }

    [Fact(DisplayName = "a late correction updates a saved recording without restoring a removed one")]
    public void LateCorrections()
    {
        using var tmp = new TempDir();
        var history = new DictationHistory(tmp.Path, 10);
        var first = new DictationHistory.Entry(Guid.NewGuid(), DateTimeOffset.UtcNow, "Guess");
        var next = new DictationHistory.Entry(Guid.NewGuid(), first.At.AddSeconds(1), "Next");
        history.Finish(first, first.Id, 10);
        history.Draft(next, 10);
        history.Finish(first with { Words = "Correction" }, first.Id, 10, correctionOnly: true);
        Assert.Equal("Correction", Assert.Single(history.Entries).Words);
        history.Remove(first.Id);
        history.Finish(first, first.Id, 10, correctionOnly: true);
        Assert.Empty(history.Entries);
        Assert.Equal(next, Assert.Single(new DictationHistory(tmp.Path, 10).Entries));
    }
}
