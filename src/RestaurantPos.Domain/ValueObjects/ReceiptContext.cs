using System.Text.Json;
using System.Text.Json.Serialization;

namespace RestaurantPos.Domain.ValueObjects;

/// <summary>En-tête d'un reçu tel qu'imprimé à l'encaissement. L'ordre des propriétés fait partie du texte signé.</summary>
public sealed record ReceiptContext(
    string TableNumber, int Destination, string OperatorName, string CompanyName, string AddressLines, string Siret, string VatNumber,
    string SoftwareVersion, string CertificateNumber,
    // Absent quand faux : le texte signé des reçus ordinaires ne change pas.
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] bool Simulation = false)
{
    private static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    public string ToJson() => JsonSerializer.Serialize(this, Options);
}
