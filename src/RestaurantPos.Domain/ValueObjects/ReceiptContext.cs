using System.Text.Json;
using System.Text.Json.Serialization;

namespace RestaurantPos.Domain.ValueObjects;

/// <summary>En-tête d'un reçu tel qu'imprimé à l'encaissement. L'ordre des propriétés fait partie du texte signé.</summary>
public sealed record ReceiptContext(
    string TableNumber, int Destination, string OperatorName, string CompanyName, string AddressLines, string Siret, string VatNumber,
    string SoftwareVersion, string CertificateNumber,
    // Couverts de la table au paiement ; absent quand 0 (vente au comptoir, reçus antérieurs) : leur texte signé ne change pas.
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] int Covers = 0,
    // Absent quand faux : le texte signé des reçus ordinaires ne change pas.
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] bool Simulation = false)
{
    private static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    public string ToJson() => JsonSerializer.Serialize(this, Options);

    /// <summary>Contexte figé d'un reçu au paiement fictif (TPE simulateur, compte de test) : exclu du FEC, signalé sur X et Z.</summary>
    public static bool IsSimulation(string? contextJson) =>
        contextJson is not null && contextJson.Contains("\"simulation\":true", System.StringComparison.Ordinal);
}
