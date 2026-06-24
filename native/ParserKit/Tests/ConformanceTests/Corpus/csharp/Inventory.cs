// Inventory.cs — records, LINQ, generics and async. Comments and strings hold
// apostrophes and delimiters that must not trip the scanner.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;

namespace Acme.Inventory
{
    public record Product(int Id, string Name, decimal Price)
    {
        // This line's apostrophe and the ) ] } below live in a comment.
        public bool IsExpensive => Price > 100m; // don't flag this )]} text
    }

    public interface IRepository<T> where T : class
    {
        Task<IReadOnlyList<T>> AllAsync();
    }

    public sealed class ProductService
    {
        private readonly IRepository<Product> _repo;

        public ProductService(IRepository<Product> repo) => _repo = repo;

        public async Task<decimal> TotalValueAsync(Func<Product, bool> filter)
        {
            var products = await _repo.AllAsync();
            return products.Where(filter).Sum(p => p.Price);
        }

        public IEnumerable<string> Labels(IEnumerable<Product> products) =>
            from p in products
            where p.Price > 0m
            orderby p.Name
            select $"{p.Name}: {p.Price:C} (id={p.Id})";

        // Nullable, pattern matching and a switch expression.
        public string Tier(Product? p) => p switch
        {
            null => "n/a",
            { Price: > 500m } => "premium",
            { Price: > 100m } => "standard",
            _ => "budget",
        };
    }
}
