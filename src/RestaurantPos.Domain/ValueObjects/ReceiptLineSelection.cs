namespace RestaurantPos.Domain.ValueObjects;

/// <summary>Une ligne choisie pour un paiement par article : <c>Quantity</c> unités (1 à la quantité de la ligne), partagées entre <c>SharedBy</c> convives (1 à 12).</summary>
public sealed record ReceiptLineSelection(Guid OrderItemId, int Quantity, int SharedBy);

/// <summary>Montant d'une sélection : total et part de chaque ligne (centimes TTC).</summary>
public sealed record SelectionQuote(long TotalCents, IReadOnlyDictionary<Guid, long> AmountByItem);

/// <summary>
/// Sélection refusée. <see cref="Code"/> : <c>invalid_selection</c> (vide, ligne inconnue, répétée ou offerte, quantité ou partage hors limites),
/// <c>line_exhausted</c> (ligne déjà payée en totalité), <c>amount_mismatch</c> (somme réglée différente du devis).
/// </summary>
public sealed class LineSelectionException : InvalidOperationException
{
    public const int MaxSharedBy = 12;

    public LineSelectionException() : base("invalid_selection") => Code = "invalid_selection";

    public LineSelectionException(string code) : base(code) => Code = code;

    public LineSelectionException(string code, Exception innerException) : base(code, innerException) => Code = code;

    public string Code { get; }
}
