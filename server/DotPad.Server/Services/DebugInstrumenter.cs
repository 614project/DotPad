using System.Collections.Immutable;
using Microsoft.CodeAnalysis;
using Microsoft.CodeAnalysis.Text;
using CS = Microsoft.CodeAnalysis.CSharp;
using CSS = Microsoft.CodeAnalysis.CSharp.Syntax;
using VB = Microsoft.CodeAnalysis.VisualBasic;
using VBS = Microsoft.CodeAnalysis.VisualBasic.Syntax;

namespace DotPad.Server.Services;

/// <summary>A statement the debugger can stop at: where it starts and which locals it shows.</summary>
public sealed record DebugStatement(int Line, int Column, int EndLine, int EndColumn, int Method, IReadOnlyList<string> Locals);

/// <summary>What the instrumented program's statement and method ids mean.</summary>
public sealed record DebugMap(IReadOnlyList<DebugStatement> Statements, IReadOnlyList<string> Methods)
{
    /// <summary>Statement ids for a breakpoint on <paramref name="line"/> (0-based): the statements starting on
    /// that line, or else on the next line that has one.</summary>
    public IEnumerable<int> IdsForLine(int line)
    {
        var target = Statements.Where(s => s.Line >= line).Select(s => s.Line).DefaultIfEmpty(-1).Min();
        if (target < 0) return [];
        return Statements.Select((s, i) => (s, i)).Where(x => x.s.Line == target).Select(x => x.i);
    }
}

/// <summary>
/// Rewrites C# and Visual Basic programs for DotPad's debugger. Every statement gets a call in front of it, on the
/// same line, that asks the debuggee runtime (<c>DotPad.Debugging.Dbg</c>) whether to stop and, only then, hands
/// over the values of the locals in scope; method bodies report entry and exit for the call stack and step over /
/// step out. Nothing is added on new lines, so line numbers (and exception stack traces) stay those of the source.
/// </summary>
public static class DebugInstrumenter
{
    const string CsDbg = "global::DotPad.Debugging.Dbg";
    const string VbDbg = "Global.DotPad.Debugging.Dbg";
    const int MaxLocals = 60;

    sealed class Inserts
    {
        readonly List<(int Position, int Order, int Seq, string Text)> _items = [];

        /// <summary>Order at one position: 0 closes an embedded statement, 1 closes a method body,
        /// 2 opens a method body, 3 opens an embedded statement / steps.</summary>
        public void Add(int position, int order, string text) => _items.Add((position, order, _items.Count, text));

        public SourceText Apply(SourceText text) => text.WithChanges(
            _items.GroupBy(i => i.Position).OrderBy(g => g.Key).Select(g =>
                new TextChange(new TextSpan(g.Key, 0), string.Concat(g.OrderBy(i => i.Order).ThenBy(i => i.Order == 0 ? -i.Seq : i.Seq).Select(i => i.Text)))));
    }

    // ------------------------------------------------------------------ C#

    public static (SourceText Text, DebugMap Map) InstrumentCSharp(SemanticModel model, CancellationToken ct)
    {
        var tree = model.SyntaxTree;
        var root = (CSS.CompilationUnitSyntax)tree.GetRoot(ct);
        var text = tree.GetText(ct);
        var inserts = new Inserts();
        var statements = new List<DebugStatement>();
        var methods = new List<string>();
        var methodIds = new Dictionary<SyntaxNode, int>();

        int MethodOf(SyntaxNode node)
        {
            for (var n = node.Parent; n is not null; n = n.Parent)
                if (methodIds.TryGetValue(n, out var id)) return id;
            return -1;
        }

        // Method frames first, so statements know their method.
        foreach (var node in root.DescendantNodes())
        {
            CSS.BlockSyntax? body;
            string name;
            switch (node)
            {
                case CSS.BaseMethodDeclarationSyntax { Body: { } b } m:
                    body = b;
                    name = CSharpMethodName(m);
                    break;
                case CSS.AccessorDeclarationSyntax { Body: { } b } a:
                    body = b;
                    name = Qualified(ContainerName(a), a.Keyword.Text);
                    break;
                case CSS.LocalFunctionStatementSyntax { Body: { } b } f:
                    body = b;
                    name = Qualified(ContainerName(f), f.Identifier.Text);
                    break;
                default:
                    continue;
            }
            var id = methods.Count;
            methods.Add(name);
            methodIds[node] = id;
            // Async methods and iterators resume on other threads and from the state machine: they get no frame
            // (their statements still stop and show the method's name).
            if (IsAsyncOrIterator(node, body)) continue;
            inserts.Add(body.OpenBraceToken.Span.End, 2, $" {CsDbg}.Enter({id}); try {{");
            inserts.Add(body.CloseBraceToken.SpanStart, 1, $"}} finally {{ {CsDbg}.Leave(); }} ");
        }

        foreach (var statement in root.DescendantNodes().OfType<CSS.StatementSyntax>())
        {
            ct.ThrowIfCancellationRequested();
            if (statement is CSS.BlockSyntax or CSS.LocalFunctionStatementSyntax or CSS.EmptyStatementSyntax) continue;
            var embedded = IsEmbedded(statement);
            if (!embedded && statement.Parent is not (CSS.BlockSyntax or CSS.SwitchSectionSyntax or CSS.GlobalStatementSyntax)) continue;

            var locals = CSharpLocals(model, statement, ct);
            var id = statements.Count;
            var span = statement.GetLocation().GetLineSpan();
            var firstLineEnd = text.Lines[span.StartLinePosition.Line].End;
            statements.Add(new DebugStatement(span.StartLinePosition.Line, span.StartLinePosition.Character,
                span.StartLinePosition.Line, Math.Min(statement.Span.End, firstLineEnd) - text.Lines[span.StartLinePosition.Line].Start,
                MethodOf(statement), locals.Select(l => l.Display).ToArray()));

            var values = locals.Count == 0 ? "new object[0]" : $"new object[] {{ {string.Join(", ", locals.Select(l => l.Expression))} }}";
            var step = $"{CsDbg}.Step({id}, {CsDbg}.Hit({id}) ? {values} : null); ";
            if (embedded)
            {
                inserts.Add(statement.SpanStart, 3, "{ " + step);
                inserts.Add(statement.Span.End, 0, " }");
            }
            else
            {
                inserts.Add(statement.SpanStart, 3, step);
            }
        }

        return (inserts.Apply(text), new DebugMap(statements, methods));
    }

    static bool IsEmbedded(CSS.StatementSyntax s) => s.Parent switch
    {
        CSS.IfStatementSyntax p => p.Statement == s,
        CSS.ElseClauseSyntax => true,
        CSS.WhileStatementSyntax p => p.Statement == s,
        CSS.DoStatementSyntax p => p.Statement == s,
        CSS.ForStatementSyntax p => p.Statement == s,
        CSS.CommonForEachStatementSyntax p => p.Statement == s,
        CSS.UsingStatementSyntax p => p.Statement == s,
        CSS.LockStatementSyntax p => p.Statement == s,
        CSS.FixedStatementSyntax p => p.Statement == s,
        CSS.LabeledStatementSyntax p => p.Statement == s,
        _ => false,
    };

    static bool IsAsyncOrIterator(SyntaxNode function, SyntaxNode body)
    {
        var modifiers = function switch
        {
            CSS.BaseMethodDeclarationSyntax m => m.Modifiers,
            CSS.LocalFunctionStatementSyntax f => f.Modifiers,
            CSS.AccessorDeclarationSyntax a => a.Modifiers,
            _ => default,
        };
        if (modifiers.Any(CS.SyntaxKind.AsyncKeyword)) return true;
        return body.DescendantNodes(n => n == body || !IsFunction(n)).OfType<CSS.YieldStatementSyntax>().Any();
    }

    static bool IsFunction(SyntaxNode n) =>
        n is CSS.AnonymousFunctionExpressionSyntax or CSS.LocalFunctionStatementSyntax or CSS.BaseMethodDeclarationSyntax or CSS.AccessorDeclarationSyntax;

    static string ContainerName(SyntaxNode node)
    {
        var parts = new List<string>();
        for (var n = node.Parent; n is not null; n = n.Parent)
        {
            switch (n)
            {
                case CSS.BaseTypeDeclarationSyntax t: parts.Add(t.Identifier.Text); break;
                case CSS.PropertyDeclarationSyntax p: parts.Add(p.Identifier.Text); break;
                case CSS.IndexerDeclarationSyntax: parts.Add("this[]"); break;
                case CSS.EventDeclarationSyntax e: parts.Add(e.Identifier.Text); break;
                case CSS.MethodDeclarationSyntax m: parts.Add(m.Identifier.Text); break;
                case CSS.LocalFunctionStatementSyntax f: parts.Add(f.Identifier.Text); break;
            }
        }
        parts.Reverse();
        return string.Join(".", parts);
    }

    static string Qualified(string container, string name) => container.Length == 0 ? name : $"{container}.{name}";

    static string CSharpMethodName(CSS.BaseMethodDeclarationSyntax m)
    {
        var name = m switch
        {
            CSS.MethodDeclarationSyntax x => x.Identifier.Text,
            CSS.ConstructorDeclarationSyntax x => x.Identifier.Text,
            CSS.DestructorDeclarationSyntax x => "~" + x.Identifier.Text,
            CSS.OperatorDeclarationSyntax x => "operator " + x.OperatorToken.Text,
            CSS.ConversionOperatorDeclarationSyntax x => "operator " + x.Type,
            _ => "?",
        };
        var parameters = string.Join(", ", m.ParameterList.Parameters.Select(p => p.Type?.ToString() ?? p.Identifier.Text));
        return Qualified(ContainerName(m), $"{name}({parameters})");
    }

    sealed record LocalSlot(string Display, string Expression);

    static List<LocalSlot> CSharpLocals(SemanticModel model, CSS.StatementSyntax statement, CancellationToken ct)
    {
        var position = statement.SpanStart;
        // The innermost function: values from outer functions would have to be captured, which changes (or breaks)
        // the program for ref locals, ref parameters, static lambdas and structs.
        SyntaxNode? function = statement.Ancestors().FirstOrDefault(IsFunction);
        var scope = function?.Span ?? statement.SyntaxTree.GetRoot(ct).FullSpan;

        ImmutableHashSet<ISymbol>? assigned = null;
        try
        {
            var flow = model.AnalyzeDataFlow(statement);
            if (flow is { Succeeded: true }) assigned = flow.DefinitelyAssignedOnEntry.ToImmutableHashSet(SymbolEqualityComparer.Default);
        }
        catch
        {
            // No flow analysis here: show parameters only.
        }

        var result = new List<LocalSlot>();
        var enclosing = model.GetEnclosingSymbol(position, ct);
        if (function is CSS.BaseMethodDeclarationSyntax or CSS.AccessorDeclarationSyntax &&
            enclosing is { IsStatic: false, ContainingType: { } type } &&
            !(type.IsValueType && (enclosing as IMethodSymbol)?.MethodKind == MethodKind.Constructor) &&
            !type.IsRefLikeType)
        {
            result.Add(new("this", "this"));
        }

        foreach (var symbol in model.LookupSymbols(position).OrderBy(s => s.Locations.FirstOrDefault()?.SourceSpan.Start ?? -1))
        {
            ITypeSymbol? typeSymbol;
            switch (symbol)
            {
                case ILocalSymbol local:
                    typeSymbol = local.Type;
                    var declaration = local.DeclaringSyntaxReferences.FirstOrDefault()?.Span;
                    if (declaration is null || !scope.Contains(declaration.Value) || declaration.Value.Start >= position) continue;
                    if (statement.Span.Contains(declaration.Value)) continue;
                    if (!local.IsConst && (assigned is null || !assigned.Contains(local))) continue;
                    break;
                case IParameterSymbol parameter:
                    typeSymbol = parameter.Type;
                    if (parameter.RefKind == RefKind.Out && (assigned is null || !assigned.Contains(parameter))) continue;
                    var p = parameter.DeclaringSyntaxReferences.FirstOrDefault()?.Span;
                    if (p is null ? !(function is null && parameter.Name == "args") : !scope.Contains(p.Value)) continue;
                    break;
                default:
                    continue;
            }
            if (!CanBox(typeSymbol)) continue;
            var name = symbol.Name;
            var expression = CS.SyntaxFacts.GetKeywordKind(name) != CS.SyntaxKind.None ? "@" + name : name;
            result.Add(new(name, expression));
            if (result.Count >= MaxLocals) break;
        }
        return result;
    }

    static bool CanBox(ITypeSymbol? type) => type is not null &&
        !type.IsRefLikeType && type.TypeKind is not (TypeKind.Pointer or TypeKind.FunctionPointer) &&
        !(type is ITypeParameterSymbol { AllowsRefLikeType: true }) && type.SpecialType != SpecialType.System_Void;

    // ------------------------------------------------------------------ Visual Basic

    public static (SourceText Text, DebugMap Map) InstrumentVisualBasic(SemanticModel model, CancellationToken ct)
    {
        var tree = model.SyntaxTree;
        var root = tree.GetRoot(ct);
        var text = tree.GetText(ct);
        var inserts = new Inserts();
        var statements = new List<DebugStatement>();
        var methods = new List<string>();
        var methodIds = new Dictionary<SyntaxNode, int>();

        foreach (var block in root.DescendantNodes().OfType<VBS.MethodBlockBaseSyntax>())
        {
            var header = block.BlockStatement;
            var id = methods.Count;
            methods.Add(VbMethodName(block));
            methodIds[block] = id;
            // No frame (the statements still show the method's name) for async methods and iterators, constructors
            // (which must call MyBase.New first), empty methods and bodies that start with a label (which must begin
            // its line): a method header cannot share its line with statements, so the frame opens at the start of
            // the first statement's line.
            if (header.Modifiers.Any(m => m.IsKind(VB.SyntaxKind.AsyncKeyword) || m.IsKind(VB.SyntaxKind.IteratorKeyword))) continue;
            if (block is VBS.ConstructorBlockSyntax) continue;
            if (block.Statements.FirstOrDefault() is not { } first || first is VBS.LabelStatementSyntax) continue;
            inserts.Add(first.SpanStart, 2, $"{VbDbg}.Enter({id}) : Try : ");
            inserts.Add(block.EndBlockStatement.SpanStart, 1, $"Finally : {VbDbg}.Leave() : End Try : ");
        }

        foreach (var statement in root.DescendantNodes().OfType<VBS.StatementSyntax>())
        {
            ct.ThrowIfCancellationRequested();
            if (!InStatementList(statement)) continue;
            if (statement is VBS.LabelStatementSyntax or VBS.EmptyStatementSyntax) continue;
            if (IsConstructorCall(statement)) continue;

            var function = statement.Ancestors().FirstOrDefault(n => n is VBS.MethodBlockBaseSyntax or VBS.LambdaExpressionSyntax);
            if (function is null) continue;
            var locals = VbLocals(model, statement, function);
            var id = statements.Count;
            var span = statement.GetLocation().GetLineSpan();
            var lineInfo = text.Lines[span.StartLinePosition.Line];
            var method = function is VBS.MethodBlockBaseSyntax && methodIds.TryGetValue(function, out var m) ? m : -1;
            statements.Add(new DebugStatement(span.StartLinePosition.Line, span.StartLinePosition.Character,
                span.StartLinePosition.Line, Math.Min(statement.Span.End, lineInfo.End) - lineInfo.Start, method,
                locals.Select(l => l.Display).ToArray()));
            var values = $"New Object() {{{string.Join(", ", locals.Select(l => l.Expression))}}}";
            inserts.Add(statement.SpanStart, 3, $"{VbDbg}.Step({id}, If({VbDbg}.Hit({id}), {values}, Nothing)) : ");
        }

        return (inserts.Apply(text), new DebugMap(statements, methods));
    }

    static bool InStatementList(VBS.StatementSyntax s) => s.Parent switch
    {
        VBS.MethodBlockBaseSyntax p => p.Statements.Contains(s),
        VBS.MultiLineLambdaExpressionSyntax p => p.Statements.Contains(s),
        VBS.MultiLineIfBlockSyntax p => p.Statements.Contains(s),
        VBS.ElseIfBlockSyntax p => p.Statements.Contains(s),
        VBS.ElseBlockSyntax p => p.Statements.Contains(s),
        VBS.SingleLineIfStatementSyntax p => p.Statements.Contains(s),
        VBS.SingleLineElseClauseSyntax p => p.Statements.Contains(s),
        VBS.ForOrForEachBlockSyntax p => p.Statements.Contains(s),
        VBS.WhileBlockSyntax p => p.Statements.Contains(s),
        VBS.DoLoopBlockSyntax p => p.Statements.Contains(s),
        VBS.UsingBlockSyntax p => p.Statements.Contains(s),
        VBS.SyncLockBlockSyntax p => p.Statements.Contains(s),
        VBS.WithBlockSyntax p => p.Statements.Contains(s),
        VBS.TryBlockSyntax p => p.Statements.Contains(s),
        VBS.CatchBlockSyntax p => p.Statements.Contains(s),
        VBS.FinallyBlockSyntax p => p.Statements.Contains(s),
        VBS.CaseBlockSyntax p => p.Statements.Contains(s),
        _ => false,
    };

    static bool IsConstructorCall(VBS.StatementSyntax s) =>
        s is VBS.ExpressionStatementSyntax { Expression: VBS.InvocationExpressionSyntax { Expression: VBS.MemberAccessExpressionSyntax m } } &&
        m.Name.Identifier.ValueText.Equals("New", StringComparison.OrdinalIgnoreCase);

    static string VbMethodName(VBS.MethodBlockBaseSyntax block)
    {
        var type = block.Ancestors().OfType<VBS.TypeBlockSyntax>().FirstOrDefault()?.BlockStatement.Identifier.Text;
        var name = block.BlockStatement switch
        {
            VBS.MethodStatementSyntax m => m.Identifier.Text,
            VBS.OperatorStatementSyntax o => "Operator " + o.OperatorToken.Text,
            VBS.AccessorStatementSyntax a => $"{block.Ancestors().OfType<VBS.PropertyBlockSyntax>().FirstOrDefault()?.PropertyStatement.Identifier.Text}.{a.AccessorKeyword.Text}",
            _ => "?",
        };
        var parameters = block.BlockStatement.ParameterList?.Parameters
            .Select(p => p.AsClause?.Type.ToString() ?? p.Identifier.Identifier.Text) ?? [];
        return $"{(type is null ? "" : type + ".")}{name}({string.Join(", ", parameters)})";
    }

    static List<LocalSlot> VbLocals(SemanticModel model, VBS.StatementSyntax statement, SyntaxNode function)
    {
        var position = statement.SpanStart;
        var result = new List<LocalSlot>();
        var enclosing = model.GetEnclosingSymbol(position);
        if (function is VBS.MethodBlockBaseSyntax && enclosing is { IsStatic: false, ContainingType: { TypeKind: not TypeKind.Module } meType } && !meType.IsRefLikeType)
            result.Add(new("Me", "Me"));

        foreach (var symbol in model.LookupSymbols(position).OrderBy(s => s.Locations.FirstOrDefault()?.SourceSpan.Start ?? -1))
        {
            ITypeSymbol? type;
            switch (symbol)
            {
                case ILocalSymbol local:
                    type = local.Type;
                    if (local.IsFunctionValue) continue;
                    var declaration = local.DeclaringSyntaxReferences.FirstOrDefault()?.Span;
                    if (declaration is null || !function.Span.Contains(declaration.Value) || declaration.Value.Start >= position) continue;
                    if (statement.Span.Contains(declaration.Value)) continue;
                    break;
                case IParameterSymbol parameter:
                    type = parameter.Type;
                    var p = parameter.DeclaringSyntaxReferences.FirstOrDefault()?.Span;
                    if (p is null || !function.Span.Contains(p.Value)) continue;
                    break;
                default:
                    continue;
            }
            if (!CanBox(type)) continue;
            var name = symbol.Name;
            var expression = VB.SyntaxFacts.GetKeywordKind(name) != VB.SyntaxKind.None ? $"[{name}]" : name;
            result.Add(new(name, expression));
            if (result.Count >= MaxLocals) break;
        }
        return result;
    }
}
