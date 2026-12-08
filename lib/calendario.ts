export const HORARIO_MANHA = "08:30";
export const HORARIO_TARDE = "13:00";

const calendarioBrasilia = new Intl.DateTimeFormat("en-CA", {
  timeZone: "America/Sao_Paulo",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

export function hojeBrasilia(agora = new Date()) {
  const partes = calendarioBrasilia.formatToParts(agora);
  return ["year", "month", "day"].map(tipo => partes.find(parte => parte.type === tipo)?.value).join("-");
}

export function dataBrasilia(valor: string | null | undefined) {
  if (!valor) return "";
  const data = valor.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(data)) return "";
  const dia = new Date(`${data}T00:00:00Z`);
  if (!Number.isFinite(dia.valueOf()) || dia.toISOString().slice(0, 10) !== data) return "";
  if (valor.length === 10 || !/(?:Z|[+-]\d{2}(?::?\d{2})?)$/i.test(valor)) return data;
  const instante = new Date(valor.replace(/([+-]\d{2})$/, "$1:00"));
  return Number.isFinite(instante.valueOf()) ? hojeBrasilia(instante) : "";
}

export function horarioDoTurno(turno: string) {
  return turno === "Tarde" ? HORARIO_TARDE : HORARIO_MANHA;
}

export function horarioPadrao(horario: string) {
  return horario < HORARIO_TARDE ? HORARIO_MANHA : HORARIO_TARDE;
}
