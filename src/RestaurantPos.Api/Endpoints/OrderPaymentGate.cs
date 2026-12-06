namespace RestaurantPos.Api.Endpoints;

/// <summary>
/// Un seul paiement par article à la fois sur une commande, du devis jusqu'à l'écriture : le second appareil attend, puis son devis périmé est refusé
/// (<c>amount_mismatch</c>) avant tout débit du TPE. Un seul processus sert le restaurant : un verrou mémoire suffit.
/// </summary>
public static class OrderPaymentGate
{
    // shortcut: un verrou par commande jamais retiré (quelques octets par commande payée par article) ; à purger si le volume le justifie.
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<Guid, SemaphoreSlim> Gates = new();

    public static async Task<IDisposable> EnterAsync(Guid orderId, CancellationToken cancellationToken)
    {
        var gate = Gates.GetOrAdd(orderId, _ => new SemaphoreSlim(1, 1));
        await gate.WaitAsync(cancellationToken);
        return new Releaser(gate);
    }

    private sealed class Releaser(SemaphoreSlim gate) : IDisposable
    {
        public void Dispose() => gate.Release();
    }
}
