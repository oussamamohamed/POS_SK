using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;

namespace RestaurantPos.Infrastructure.Services;

/// <summary>
/// Recoupe reçus, clôtures et JET : retirer la fin d'une chaîne la laisse valide, seules les autres tables le montrent.
/// Un effacement cohérent d'un reçu et de son entrée reste indétectable depuis la base.
/// </summary>
internal static class FiscalCrossCheck
{
    internal sealed record Issue(string Chain, string? TerminalId, long Sequence, string Reference, string Kind);

    private sealed record Journaled(string EventType, Guid Id, string Terminal, string PeriodType, long Sequence, string? Signature, long JetSequence);

    internal static IEnumerable<Issue> Run(
        IReadOnlyList<FiscalReceipt> receipts,
        IReadOnlyList<DailyFiscalClosure> zClosures,
        IReadOnlyList<FiscalPeriodClosure> periodClosures,
        IReadOnlyList<TransactionJournalEntry> journal)
    {
        var entries = journal.Select(Read).OfType<Journaled>().OrderBy(e => e.JetSequence).ToList();
        var receiptsById = receipts.ToDictionary(r => r.Id);
        var zIds = zClosures.Select(c => c.Id).ToHashSet();
        var periodIds = periodClosures.Select(c => c.Id).ToHashSet();

        foreach (var e in entries)
        {
            if (e.EventType == JournalEventTypes.ReceiptIssued)
            {
                if (!receiptsById.TryGetValue(e.Id, out var r) || r.SignatureHash != e.Signature)
                    yield return new Issue("receipts", e.Terminal, e.Sequence, $"{e.Terminal}-{e.Sequence:D6}", "missing_receipt");
            }
            else if (e.EventType == JournalEventTypes.ZClosure)
            {
                if (!zIds.Contains(e.Id))
                    yield return new Issue("z_closures", e.Terminal, e.Sequence, $"{e.Terminal}-Z-{e.Sequence:D6}", "missing_closure");
            }
            else if (!periodIds.Contains(e.Id))
            {
                yield return new Issue("period_closures", e.Terminal, e.Sequence, $"{e.Terminal}-{e.PeriodType}-{e.Sequence:D6}", "missing_closure");
            }
        }

        // Sens inverse (fin du journal effacée). Exigé à partir du premier numéro journalisé : les bases existantes n'ont pas d'entrée avant.
        var journaledIds = entries.Select(e => e.Id).ToHashSet();
        var first = entries.GroupBy(e => (e.EventType, e.Terminal, e.PeriodType)).ToDictionary(g => g.Key, g => g.Min(e => e.Sequence));
        bool Expected(string type, string terminal, string periodType, long sequence) =>
            first.TryGetValue((type, terminal, periodType), out var min) && sequence >= min;

        var unjournaled = receipts
            .Where(r => !journaledIds.Contains(r.Id) && Expected(JournalEventTypes.ReceiptIssued, r.TerminalId, "", r.SequenceNumber))
            .Select(r => (Sequence: r.SequenceNumber, Reference: r.ReceiptNumber))
            .Concat(zClosures
                .Where(c => !journaledIds.Contains(c.Id) && Expected(JournalEventTypes.ZClosure, c.TerminalId, "", c.ClosureSequence))
                .Select(c => (Sequence: c.ClosureSequence, Reference: $"{c.TerminalId}-Z-{c.ClosureSequence:D6}")))
            .Concat(periodClosures
                .Where(c => !journaledIds.Contains(c.Id) && Expected(JournalEventTypes.PeriodClosure, c.TerminalId, PeriodTypeName(c.PeriodType), c.ClosureSequence))
                .Select(c => (Sequence: c.ClosureSequence, Reference: $"{c.TerminalId}-{PeriodTypeName(c.PeriodType)}-{c.ClosureSequence:D6}")));
        foreach (var (sequence, reference) in unjournaled)
            yield return new Issue("journal", null, sequence, reference, "missing_journal_entry");

        foreach (var z in zClosures.OrderBy(c => c.ClosureSequence))
        {
            // Mêmes bornes et mêmes terminaux que le rapport X qui a produit le total.
            bool main = z.TerminalId is "" or "POS_MAIN_TERM";
            long total = receipts
                .Where(r => (r.TerminalId == z.TerminalId || (main && r.TerminalId is "POS_MAIN_TERM" or "POS01"))
                            && r.CreatedAtUtc >= z.PeriodStartUtc && r.CreatedAtUtc <= z.PeriodEndUtc)
                .Sum(r => r.TotalTtcAmount.AmountInCents);
            if (total != z.TotalSalesTtc.AmountInCents)
                yield return new Issue("z_closures", z.TerminalId, z.ClosureSequence, $"{z.TerminalId}-Z-{z.ClosureSequence:D6}", "total_mismatch");
        }
    }

    private static string PeriodTypeName(FiscalPeriodType type) => type == FiscalPeriodType.Monthly ? "monthly" : "annual";

    private static Journaled? Read(TransactionJournalEntry entry)
    {
        var idName = entry.EventType switch
        {
            JournalEventTypes.ReceiptIssued => "ReceiptId",
            JournalEventTypes.ZClosure => "ClosureId",
            JournalEventTypes.PeriodClosure => "PeriodClosureId",
            _ => null
        };
        if (idName is null || entry.ChainSequence is not { } jetSequence) return null;
        try
        {
            using var doc = JsonDocument.Parse(entry.PayloadJson);
            var root = doc.RootElement;
            return new Journaled(
                entry.EventType,
                root.GetProperty(idName).GetGuid(),
                root.GetProperty("TerminalId").GetString() ?? "",
                root.TryGetProperty("PeriodType", out var type) ? type.GetString() ?? "" : "",
                root.GetProperty(entry.EventType == JournalEventTypes.ReceiptIssued ? "SequenceNumber" : "ClosureSequence").GetInt64(),
                root.TryGetProperty("SignatureHash", out var signature) ? signature.GetString() : null,
                jetSequence);
        }
        catch (Exception ex) when (ex is JsonException or KeyNotFoundException or InvalidOperationException or FormatException)
        {
            // Charge utile illisible : la chaîne du JET la signale déjà si elle a été modifiée.
            return null;
        }
    }
}
