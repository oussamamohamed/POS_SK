namespace RestaurantPos.Application.Common.Interfaces;

/// <summary>Opération qui changerait les montants d'une commande dont un reçu actif fige déjà les lignes.</summary>
public sealed class OrderLockedByReceiptException : InvalidOperationException
{
    public OrderLockedByReceiptException() : base("A receipt already exists for this order.") { }

    public OrderLockedByReceiptException(string message) : base(message) { }

    public OrderLockedByReceiptException(string message, Exception innerException) : base(message, innerException) { }
}
