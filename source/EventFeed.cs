using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Dalamud.Plugin.Ipc;

namespace GrabbySlappy;

public sealed partial class Plugin {
    internal const string EventsPollGate = "GrabbySlappy.Events.Poll";
    private const int EventFeedKeep = 128;
    private const int EventFeedQueueMax = 64;
    private const long EventFeedKissGraceMs = 250;

    private readonly ConcurrentQueue<(string Kind, string Phase, nint From, nint On, long Time)> eventFeedNoted = new();
    private readonly List<EventFeedItem> eventFeed = new();
    private readonly object eventFeedLock = new();
    private readonly Dictionary<(nint Kisser, nint Target), long> eventFeedKisses = new();
    private long eventFeedSeq = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() * 1000;

    private sealed record EventFeedItem(long Seq, long Time, string Kind, string Phase, string Actor, string Target);

    private void EventFeedNote(string kind, string phase, nint from, nint on) {
        if(!config.Enabled || eventFeedNoted.Count >= EventFeedQueueMax) return;
        if(toyPropHolders.TryGetValue(from, out var holder)) from = holder;
        eventFeedNoted.Enqueue((kind, phase, from, on, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()));
    }

    private void EventFeedKisses() {
        var nowMs = Environment.TickCount64;
        foreach(var kiss in kissNow) {
            var key = (kiss.Kisser, kiss.Target);
            if(!eventFeedKisses.ContainsKey(key)) EventFeedNote("kiss", "start", kiss.Kisser, kiss.Target);
            eventFeedKisses[key] = nowMs;
        }
        if(eventFeedKisses.Count == 0) return;
        foreach(var (key, seen) in eventFeedKisses.ToList()) {
            if(nowMs - seen < EventFeedKissGraceMs) continue;
            eventFeedKisses.Remove(key);
            EventFeedNote("kiss", "stop", key.Kisser, key.Target);
        }
    }

    private void UpdateEventFeed() {
        EventFeedKisses();
        if(eventFeedNoted.IsEmpty) return;
        var me = SelfActor()?.Address ?? 0;
        while(eventFeedNoted.TryDequeue(out var noted)) {
            if(me == 0 || (noted.From != me && noted.On != me)) continue;
            var actor = noted.From == 0 ? string.Empty : NameOf(noted.From);
            var target = noted.On == 0 ? string.Empty : NameOf(noted.On);
            lock(eventFeedLock) {
                eventFeed.Add(new EventFeedItem(++eventFeedSeq, noted.Time, noted.Kind, noted.Phase, actor, target));
                if(eventFeed.Count > EventFeedKeep) eventFeed.RemoveRange(0, eventFeed.Count - EventFeedKeep);
            }
        }
    }

    private string EventFeedSince(long since) {
        List<EventFeedItem> fresh;
        lock(eventFeedLock) fresh = eventFeed.Where(e => e.Seq > since).ToList();
        return JsonSerializer.Serialize(new {
            events = fresh.Select(e => new { seq = e.Seq, time = e.Time, kind = e.Kind, phase = e.Phase, actor = e.Actor, target = e.Target, zone = string.Empty }),
        });
    }

    private void RegisterEventsIpc() {
        var poll = Interface.GetIpcProvider<long, string>(EventsPollGate);
        poll.RegisterFunc(since => IpcTry("Events.Poll", () => EventFeedSince(since), "{\"events\":[]}"));
        ipcGposeOff.Add(poll.UnregisterFunc);
    }
}
