"use client";

import Image from "next/image";
import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import { supabase } from "@/lib/supabase";

type PerfilAcesso = "admin" | "operacional" | null;

const caminhosIcones: Record<string, string> = {
  "/": "M3 10l9-7 9 7v11h-6v-7H9v7H3z",
  "/agenda": "M3 5h18v16H3z M3 10h18 M7 3v4 M17 3v4 M7 14h2 M12 14h2 M7 18h2",
  "/clientes-pets": "M16 21v-2a4 4 0 0 0-4-4H7a4 4 0 0 0-4 4v2 M9.5 3a4 4 0 1 0 0 8 4 4 0 0 0 0-8 M20 8v6 M17 11h6",
  "/pagamentos": "M3 5h18v14H3z M3 10h18 M7 15h4",
  "/relatorios": "M3 3v18h18 M7 17v-5 M12 17V7 M17 17V4",
  "/configuracoes": "M4 6h16 M4 12h16 M4 18h16 M8 3v6 M16 9v6 M10 15v6",
};

const itensMenu = [
  { nome: "Início", href: "/", icone: "🏠", somenteAdmin: false },
  { nome: "Agenda", href: "/agenda", icone: "📅", somenteAdmin: false },
  { nome: "Clientes & Pets", href: "/clientes-pets", icone: "🐾", somenteAdmin: false },
  { nome: "Pagamentos", href: "/pagamentos", icone: "💳", somenteAdmin: true },
  { nome: "Relatórios", href: "/relatorios", icone: "📊", somenteAdmin: true },
  { nome: "Configurações", href: "/configuracoes", icone: "⚙️", somenteAdmin: true },
];

export default function MenuLateral() {
  const pathname = usePathname();
  const router = useRouter();

  const [saindo, setSaindo] = useState(false);
  const [nomeUsuario, setNomeUsuario] = useState("");
  const [perfilUsuario, setPerfilUsuario] = useState<PerfilAcesso>(null);
  const [carregandoPerfil, setCarregandoPerfil] = useState(true);
  const [menuAberto, setMenuAberto] = useState(false);
  const abrirMenu = useRef<HTMLButtonElement>(null);
  const fecharMenu = useRef<HTMLButtonElement>(null);
  const painel = useRef<HTMLElement>(null);

  useEffect(() => {
    let ativo = true;

    async function carregarUsuario() {
      if (!ativo) return;

      setCarregandoPerfil(true);
      setPerfilUsuario(null);
      setNomeUsuario("");

      try {
        const {
          data: { session },
          error: erroSessao,
        } = await supabase.auth.getSession();

        if (erroSessao) throw erroSessao;
        if (!ativo) return;

        if (!session?.user) {
          setCarregandoPerfil(false);
          return;
        }

        const { data: perfil, error: erroPerfil } =
          await supabase
            .from("perfis")
            .select("nome, perfil")
            .eq("id", session.user.id)
            .maybeSingle();

        if (erroPerfil) throw erroPerfil;
        if (!ativo) return;

        setNomeUsuario(perfil?.nome || "");

        if (
          perfil?.perfil === "admin" ||
          perfil?.perfil === "operacional"
        ) {
          setPerfilUsuario(perfil.perfil);
        }
      } catch (erro) {
        console.error("Não foi possível carregar o perfil:", erro);
      } finally {
        if (ativo) setCarregandoPerfil(false);
      }
    }

    void carregarUsuario();

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange(() => {
      setTimeout(() => {
        if (ativo) void carregarUsuario();
      }, 0);
    });

    return () => {
      ativo = false;
      subscription.unsubscribe();
    };
  }, []);

  useEffect(() => {
    if (!menuAberto) return;
    fecharMenu.current?.focus();
    const botao = abrirMenu.current;

    const aoPressionar = (evento: KeyboardEvent) => {
      if (evento.key === "Escape") {
        setMenuAberto(false);
      }
      if (evento.key === "Tab" && painel.current?.getClientRects().length) {
        const itens = painel.current.querySelectorAll<HTMLElement>("a[href], button:not(:disabled)");
        const primeiro = itens[0];
        const ultimo = itens[itens.length - 1];
        if (evento.shiftKey && document.activeElement === primeiro && ultimo) {
          evento.preventDefault();
          ultimo.focus();
        } else if (!evento.shiftKey && document.activeElement === ultimo && primeiro) {
          evento.preventDefault();
          primeiro.focus();
        }
      }
    };

    window.addEventListener("keydown", aoPressionar);

    return () => {
      window.removeEventListener("keydown", aoPressionar);
      botao?.focus();
    };
  }, [menuAberto]);

  async function sair() {
    if (saindo) return;

    setSaindo(true);

    try {
      const { error } = await supabase.auth.signOut();

      if (error) throw error;

      setPerfilUsuario(null);
      setNomeUsuario("");

      router.replace("/login");
      router.refresh();
    } catch (erro) {
      console.error("Erro ao sair:", erro);
      alert("Não foi possível sair. Tente novamente.");
      setSaindo(false);
    }
  }

  const itensVisiveis = perfilUsuario
    ? itensMenu.filter(
        (item) =>
          !item.somenteAdmin ||
          perfilUsuario === "admin"
      )
    : [];

  const tipoUsuario =
    perfilUsuario === "admin"
      ? "Administrador"
      : "Operacional";

  const conteudo = (
    <>
      {/* LOGO OFICIAL AGROMINAS */}
      <div className="border-b border-emerald-900/10 px-4 pb-3 pt-3">
        <Link
          href="/"
          onClick={() => setMenuAberto(false)}
          className="flex flex-col items-center rounded-xl outline-none focus-visible:ring-2 focus-visible:ring-emerald-500"
        >
          <Image
            src="/logo-agrominas.jpg"
            alt="Logo oficial AGROMINAS Agropecuária"
            width={230}
            height={230}
            priority
            className="h-auto w-full max-w-[120px] object-contain"
          />

          <p className="mt-1 text-center text-[11px] font-bold uppercase tracking-[0.12em] text-emerald-800">
            SPA PET AGROMINAS
          </p>

          <p className="mt-1 text-center text-[11px] text-slate-500">
            Gestão de banho e tosa
          </p>
        </Link>
      </div>

      {/* NAVEGAÇÃO */}
      <nav
        className="min-h-0 flex-1 overflow-y-auto px-3 py-3"
        aria-label="Navegação principal"
      >
        <p className="mb-2 px-3 text-[11px] font-bold uppercase tracking-[0.18em] text-slate-400">
          Menu principal
        </p>

        {carregandoPerfil ? (
          <p className="px-3 text-sm text-slate-500">
            Carregando menu...
          </p>
        ) : !perfilUsuario ? (
          <p className="rounded-xl bg-amber-50 px-3 py-3 text-sm text-amber-800">
            Não foi possível identificar as permissões desta conta.
          </p>
        ) : (
          <div className="space-y-1">
            {itensVisiveis.map((item) => {
              const ativo =
                item.href === "/"
                  ? pathname === "/"
                  : pathname === item.href ||
                    pathname.startsWith(`${item.href}/`);

              return (
                <Link
                  key={item.href}
                  href={item.href}
                  onClick={() => setMenuAberto(false)}
                  aria-current={
                    ativo ? "page" : undefined
                  }
                  className={`group flex min-h-10 items-center gap-3 rounded-lg border-l-[3px] px-3 py-1.5 text-sm font-semibold transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-emerald-500 ${
                    ativo
                      ? "border-emerald-600 bg-emerald-50 text-emerald-800"
                      : "border-transparent text-slate-600 hover:bg-emerald-50 hover:text-emerald-900"
                  }`}
                >
                  <span
                    className={`flex h-7 w-7 shrink-0 items-center justify-center rounded-lg text-lg ${
                      ativo
                        ? "bg-transparent"
                        : "bg-transparent"
                    }`}
                    aria-hidden="true"
                  >
                    <svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
  <path d={caminhosIcones[item.href]} />
</svg>
                  </span>

                  <span className="flex-1">
                    {item.nome}
                  </span>

                  {ativo && (
                    <span
                      className="h-1.5 w-1.5 rounded-full bg-emerald-600"
                      aria-hidden="true"
                    />
                  )}
                </Link>
              );
            })}
          </div>
        )}
      </nav>

      {/* USUÁRIO E SAIR */}
      <div className="border-t border-emerald-900/10 p-2">
        {nomeUsuario && perfilUsuario ? (
          <div className="rounded-2xl border border-emerald-100 bg-white p-2">
            <div className="flex items-center gap-3">
              <div
                className="flex h-8 w-8 shrink-0 items-center justify-center rounded-full bg-emerald-700 text-sm font-extrabold text-white"
                aria-hidden="true"
              >
                {nomeUsuario
                  .charAt(0)
                  .toLocaleUpperCase("pt-BR")}
              </div>

              <div className="min-w-0 flex-1">
                <p className="truncate text-sm font-bold text-slate-800">
                  {nomeUsuario}
                </p>

                <p className="text-xs text-slate-500">
                  {tipoUsuario}
                </p>
              </div>
            </div>

            <button
              type="button"
              onClick={() => void sair()}
              disabled={saindo}
              className="mt-2 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 py-1.5 text-sm font-semibold text-slate-600 transition hover:border-rose-200 hover:bg-rose-50 hover:text-rose-700 disabled:cursor-wait disabled:opacity-50"
            >
              {saindo
                ? "Saindo..."
                : "↪ Sair da conta"}
            </button>
          </div>
        ) : (
          <div className="text-center">
            <p className="px-2 text-xs text-slate-400">
              SPA PET AGROMINAS
            </p>

            {!carregandoPerfil && (
              <button
                type="button"
                onClick={() => void sair()}
                disabled={saindo}
                className="mt-2 w-full rounded-xl border border-slate-200 bg-white px-3 py-2 text-sm text-slate-600 disabled:opacity-50"
              >
                {saindo
                  ? "Saindo..."
                  : "↪ Sair da conta"}
              </button>
            )}
          </div>
        )}
      </div>
    </>
  );

  return (
    <>
      {/* BOTÃO DO MENU NO CELULAR */}
      <button
        type="button"
        ref={abrirMenu}
        onClick={() => setMenuAberto(true)}
        aria-label="Abrir menu"
        aria-expanded={menuAberto}
        aria-controls="menu-agrominas-mobile"
        className="fixed left-3 top-3 z-40 flex h-11 w-11 items-center justify-center rounded-xl border border-emerald-200 bg-white text-xl text-emerald-900 shadow-md focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-emerald-500 md:hidden"
      >
        ☰
      </button>

      {/* MENU MOBILE */}
      {menuAberto && (
        <div className="fixed inset-0 z-50 md:hidden">
          <button
            type="button"
            className="absolute inset-0 bg-slate-950/50"
            onClick={() => setMenuAberto(false)}
            aria-label="Fechar menu"
          />

          <aside
            ref={painel}
            id="menu-agrominas-mobile"
            role="dialog"
            aria-modal="true"
            aria-label="Menu principal"
            className="ag-sidebar absolute inset-y-0 left-0 flex w-[min(85vw,290px)] flex-col shadow-2xl"
          >
            <button
              ref={fecharMenu}
              type="button"
              onClick={() => setMenuAberto(false)}
              aria-label="Fechar menu"
              className="absolute right-3 top-3 z-10 rounded-lg px-2 py-1 text-2xl text-slate-500 hover:bg-emerald-50"
            >
              ×
            </button>

            {conteudo}
          </aside>
        </div>
      )}

      {/* MENU DESKTOP */}
      <aside className="ag-sidebar sticky top-0 hidden h-dvh w-[228px] shrink-0 flex-col border-r border-emerald-100 md:flex xl:w-[248px]">
        {conteudo}
      </aside>
    </>
  );
}
