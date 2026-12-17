import { useCallback, useEffect, useState } from "react"
import { useLocation, useNavigate, useParams, useSearchParams } from "react-router-dom"
import { getPosOrderDossier, listPosOrderArchive } from "../services/posOrdersFacade"
import {
  actorLabel,
  channelLabel,
  eventPhrase,
  formatQuetzales,
  formatServiceTime,
  guatemalaToday,
  itemDetailLines,
  itemStatusLabel,
  openMinutes,
  orderBadgeTone,
  orderPlaceLabel,
  orderStatusLabel,
  ticketStatusLabel
} from "../utils/posOrderArchive"
import "./PosOrderArchive.css"

const PAGE_SIZE = 50

function readFilters(searchParams) {
  const today = guatemalaToday()
  const offset = Number(searchParams.get("offset") || 0)
  return {
    scope: searchParams.get("scope") === "closed" ? "closed" : "active",
    from: searchParams.get("from") || today,
    to: searchParams.get("to") || today,
    channel: searchParams.get("channel") || "",
    search: searchParams.get("q") || "",
    offset: Number.isFinite(offset) && offset > 0 ? offset : 0
  }
}

function Badge({ status, label }) {
  return <span className={`erp-badge erp-badge--${orderBadgeTone(status)}`}>{label}</span>
}

export default function PosOrderArchive({ stationMode = false }) {
  const navigate = useNavigate()
  const location = useLocation()
  const routeParams = useParams()
  const [searchParams, setSearchParams] = useSearchParams()
  const filters = readFilters(searchParams)
  const orderId = stationMode ? (searchParams.get("order") || "") : (routeParams.orderId || "")
  const [searchInput, setSearchInput] = useState(filters.search)
  const [searchSource, setSearchSource] = useState(filters.search)
  if (filters.search !== searchSource) {
    setSearchSource(filters.search)
    setSearchInput(filters.search)
  }
  const requestKey = [filters.scope, filters.from, filters.to, filters.channel, filters.search, filters.offset].join("|")
  const [listState, setListState] = useState({ key: "", data: null, error: "" })
  const [dossierState, setDossierState] = useState({ id: "", data: null, error: "" })
  const listLoading = listState.key !== requestKey
  const list = listLoading ? null : listState.data
  const listError = listLoading ? "" : listState.error
  const dossierLoading = Boolean(orderId) && dossierState.id !== orderId
  const dossier = dossierLoading ? null : dossierState.data
  const dossierError = dossierLoading ? "" : dossierState.error

  const writeFilters = useCallback((next) => {
    const params = new URLSearchParams(searchParams)
    if (stationMode) params.set("view", "comandas")
    if (next.scope === "closed") params.set("scope", "closed")
    else params.delete("scope")
    if (next.scope === "closed" && next.from) params.set("from", next.from)
    else params.delete("from")
    if (next.scope === "closed" && next.to) params.set("to", next.to)
    else params.delete("to")
    if (next.channel) params.set("channel", next.channel)
    else params.delete("channel")
    if (next.search) params.set("q", next.search)
    else params.delete("q")
    if (next.offset > 0) params.set("offset", String(next.offset))
    else params.delete("offset")
    setSearchParams(params, { replace: true })
  }, [searchParams, setSearchParams, stationMode])

  useEffect(() => {
    const handle = window.setTimeout(() => {
      const nextSearch = searchInput.trim()
      if (nextSearch === filters.search) return
      writeFilters({
        scope: filters.scope,
        from: filters.from,
        to: filters.to,
        channel: filters.channel,
        search: nextSearch,
        offset: 0
      })
    }, 300)
    return () => window.clearTimeout(handle)
  }, [searchInput, filters.search, filters.scope, filters.from, filters.to, filters.channel, writeFilters])

  useEffect(() => {
    let cancelled = false
    const key = requestKey
    listPosOrderArchive({
      from: filters.scope === "closed" ? filters.from : null,
      to: filters.scope === "closed" ? filters.to : null,
      scope: filters.scope,
      channel: filters.channel || null,
      search: filters.search || null,
      limit: PAGE_SIZE,
      offset: filters.offset
    }).then((result) => {
      if (cancelled) return
      setListState({
        key,
        data: result.error ? null : result.data,
        error: result.error ? (result.message || "No se pudo cargar las comandas.") : ""
      })
    })
    return () => { cancelled = true }
  }, [requestKey, filters.scope, filters.from, filters.to, filters.channel, filters.search, filters.offset])

  useEffect(() => {
    if (!orderId) return undefined
    let cancelled = false
    const requestedId = orderId
    getPosOrderDossier(requestedId).then((result) => {
      if (cancelled) return
      setDossierState({
        id: requestedId,
        data: result.error ? null : result.data,
        error: result.error ? (result.message || "No se pudo abrir la comanda.") : ""
      })
    })
    return () => { cancelled = true }
  }, [orderId])

  function openOrder(id) {
    if (stationMode) {
      const params = new URLSearchParams(searchParams)
      params.set("view", "comandas")
      params.set("order", id)
      setSearchParams(params)
      return
    }
    navigate({ pathname: `/pos/comandas/${id}`, search: location.search })
  }

  function closeOrder() {
    if (stationMode) {
      const params = new URLSearchParams(searchParams)
      params.delete("order")
      setSearchParams(params)
      return
    }
    navigate({ pathname: "/pos/comandas", search: location.search })
  }

  function continueService(id) {
    navigate(stationMode ? `/station/pos?order=${id}` : `/pos?section=pos&order=${id}`)
  }

  const rows = list?.rows || []
  const total = Number(list?.total || 0)
  const pageStart = total === 0 ? 0 : filters.offset + 1
  const pageEnd = Math.min(filters.offset + rows.length, total)
  const order = dossier?.order
  const payment = dossier?.payment

  return (
    <section className={stationMode ? "pos-order-archive pos-order-archive--embedded" : "erp-page-shell pos-order-archive"}>
      <header className="erp-module-header">
        <h1>Comandas</h1>
        <p>Consulta un servicio en curso o cerrado. La ficha reconstruye qué ocurrió, cuándo y quién intervino.</p>
      </header>

      <div className={`pos-order-archive-layout${orderId ? " is-open" : ""}`}>
        <div className="pos-order-archive-list">
          <div className="erp-filters-row">
            <div className="pos-order-archive-tabs" role="tablist" aria-label="Alcance de comandas">
              <button
                type="button"
                className={`erp-btn ${filters.scope === "active" ? "erp-btn--primary" : "erp-btn--secondary"}`}
                aria-selected={filters.scope === "active"}
                onClick={() => writeFilters({ ...filters, scope: "active", offset: 0 })}
              >
                En servicio
              </button>
              <button
                type="button"
                className={`erp-btn ${filters.scope === "closed" ? "erp-btn--primary" : "erp-btn--secondary"}`}
                aria-selected={filters.scope === "closed"}
                onClick={() => writeFilters({ ...filters, scope: "closed", offset: 0 })}
              >
                Historial
              </button>
            </div>
            {filters.scope === "closed" && (
              <>
                <label className="erp-field">
                  <span>Desde</span>
                  <input
                    type="date"
                    value={filters.from}
                    onChange={(event) => writeFilters({ ...filters, from: event.target.value, offset: 0 })}
                  />
                </label>
                <label className="erp-field">
                  <span>Hasta</span>
                  <input
                    type="date"
                    value={filters.to}
                    onChange={(event) => writeFilters({ ...filters, to: event.target.value, offset: 0 })}
                  />
                </label>
              </>
            )}
            <label className="erp-field">
              <span>Canal</span>
              <select
                value={filters.channel}
                onChange={(event) => writeFilters({ ...filters, channel: event.target.value, offset: 0 })}
              >
                <option value="">Todos</option>
                <option value="dine_in">Salón</option>
                <option value="takeout">Para llevar</option>
                <option value="delivery">Delivery</option>
                <option value="online">En línea</option>
              </select>
            </label>
            <label className="erp-field" style={{ flex: "1 1 280px" }}>
              <span>Buscar</span>
              <input
                className="erp-search-input"
                value={searchInput}
                placeholder="Mesa, mesero o comanda"
                onChange={(event) => setSearchInput(event.target.value)}
              />
            </label>
          </div>

          {listError && <p className="pos-order-archive-error">{listError}</p>}
          {listLoading && <p className="pos-order-archive-muted">Cargando comandas…</p>}
          {!listLoading && !listError && rows.length === 0 && (
            <p className="pos-order-archive-muted">
              {filters.scope === "closed"
                ? "No hay comandas cerradas en este rango."
                : "No hay comandas en servicio."}
            </p>
          )}

          <div className="pos-order-archive-cards">
            {rows.map((row) => (
              <button
                key={row.id}
                type="button"
                className={`erp-card pos-order-archive-card${row.id === orderId ? " is-selected" : ""}`}
                onClick={() => openOrder(row.id)}
              >
                <div className="erp-card__header">
                  <strong>{orderPlaceLabel(row)}</strong>
                  <Badge status={row.status} label={orderStatusLabel(row.status)} />
                </div>
                <div className="erp-card__body">
                  <span>Comanda {row.comanda_no}</span>
                  <span>{row.waiter_name || "Sin mesero"}</span>
                  <span>{formatQuetzales(row.total)}</span>
                  {row.active && <span>{openMinutes(row.created_at) ?? 0} min abierta</span>}
                </div>
              </button>
            ))}
          </div>

          <div className="pos-order-archive-table-wrap">
            <table className="erp-data-table pos-order-archive-table">
              <thead>
                <tr>
                  <th>Comanda</th>
                  <th>Lugar</th>
                  <th>Mesero</th>
                  <th>Estado</th>
                  <th>Total</th>
                  <th>Tiempo</th>
                </tr>
              </thead>
              <tbody>
                {rows.map((row) => (
                  <tr
                    key={row.id}
                    className={row.id === orderId ? "is-selected" : ""}
                    onClick={() => openOrder(row.id)}
                  >
                    <td>{row.comanda_no}</td>
                    <td>{orderPlaceLabel(row)}</td>
                    <td>{row.waiter_name || "Sin mesero"}</td>
                    <td><Badge status={row.status} label={orderStatusLabel(row.status)} /></td>
                    <td>{formatQuetzales(row.total)}</td>
                    <td>{row.active ? `${openMinutes(row.created_at) ?? 0} min` : formatServiceTime(row.paid_at || row.updated_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {total > 0 && (
            <div className="pos-order-archive-actions">
              <span className="pos-order-archive-muted">{pageStart}–{pageEnd} de {total}</span>
              <button
                type="button"
                className="erp-btn erp-btn--secondary"
                disabled={filters.offset <= 0}
                onClick={() => writeFilters({ ...filters, offset: Math.max(0, filters.offset - PAGE_SIZE) })}
              >
                Anteriores
              </button>
              <button
                type="button"
                className="erp-btn erp-btn--secondary"
                disabled={filters.offset + PAGE_SIZE >= total}
                onClick={() => writeFilters({ ...filters, offset: filters.offset + PAGE_SIZE })}
              >
                Siguientes
              </button>
            </div>
          )}
        </div>

        {orderId && (
          <article className="erp-card erp-card--report pos-order-archive-dossier">
            <div className="pos-order-archive-actions">
              <button type="button" className="erp-btn erp-btn--secondary" onClick={closeOrder}>Volver a la lista</button>
              <button
                type="button"
                className="erp-btn erp-btn--secondary"
                onClick={() => navigate(stationMode ? "/station/pos" : "/pos?section=pos")}
              >
                Ir al punto de venta
              </button>
            </div>
            {dossierLoading && <p className="pos-order-archive-muted">Abriendo comanda…</p>}
            {dossierError && <p className="pos-order-archive-error">{dossierError}</p>}
            {order && (
              <>
                <header className="erp-card__header">
                  <div>
                    <h2 style={{ margin: 0 }}>Comanda {order.comanda_no}</h2>
                    <p className="pos-order-archive-muted" style={{ margin: "8px 0 0" }}>{orderPlaceLabel(order)}</p>
                  </div>
                  <Badge status={order.status} label={orderStatusLabel(order.status)} />
                </header>
                {order.active && (
                  <button type="button" className="erp-btn erp-btn--primary" onClick={() => continueService(order.id)}>
                    Continuar servicio
                  </button>
                )}
                <dl className="pos-order-archive-meta">
                  <div><dt>Mesero</dt><dd>{order.waiter_name || "Sin mesero"}</dd></div>
                  <div><dt>Canal</dt><dd>{channelLabel(order.sales_channel)}</dd></div>
                  <div><dt>Apertura</dt><dd>{formatServiceTime(order.created_at)}</dd></div>
                  <div><dt>Envío a cocina</dt><dd>{formatServiceTime(order.sent_at)}</dd></div>
                  <div><dt>Cobro</dt><dd>{formatServiceTime(order.paid_at)}</dd></div>
                  <div><dt>Total</dt><dd>{formatQuetzales(order.total)}</dd></div>
                  <div><dt>Pagado</dt><dd>{formatQuetzales(payment?.amount_paid)}</dd></div>
                  <div><dt>Saldo</dt><dd>{formatQuetzales(payment?.balance_due)}</dd></div>
                </dl>
                {order.notes && <p>{order.notes}</p>}

                <section>
                  <h3>Productos</h3>
                  {(dossier.items || []).length === 0 ? (
                    <p className="pos-order-archive-muted">Esta comanda no tiene productos.</p>
                  ) : (
                    <ul className="pos-order-archive-lines">
                      {(dossier.items || []).map((item) => (
                        <li key={item.id} className="pos-order-archive-line">
                          <div className="erp-card__header">
                            <strong>{item.quantity} × {item.product_name}</strong>
                            <Badge status={item.status} label={itemStatusLabel(item.status)} />
                          </div>
                          {itemDetailLines(item).map((line, index) => (
                            <small key={`${item.id}-${index}`}>{line}</small>
                          ))}
                          <small>{formatQuetzales(item.total_price)}</small>
                        </li>
                      ))}
                    </ul>
                  )}
                </section>

                <section>
                  <h3>Cocina</h3>
                  {(dossier.tickets || []).length === 0 ? (
                    <p className="pos-order-archive-muted">Todavía no hay tickets de cocina.</p>
                  ) : (
                    <ul className="pos-order-archive-lines">
                      {(dossier.tickets || []).map((ticket) => (
                        <li key={ticket.id} className="pos-order-archive-line">
                          <div className="erp-card__header">
                            <strong>{ticket.area_name}</strong>
                            <Badge status={ticket.status} label={ticketStatusLabel(ticket.status)} />
                          </div>
                          <small>
                            {(ticket.items || []).map((item) => `${item.quantity} × ${item.product_name}`).join(" · ") || "Sin productos"}
                          </small>
                          <small>Listo {formatServiceTime(ticket.ready_at)} · Servido {formatServiceTime(ticket.served_at)}</small>
                        </li>
                      ))}
                    </ul>
                  )}
                </section>

                {Array.isArray(payment?.payments) && (
                  <section>
                    <h3>Pagos</h3>
                    {payment.payments.length === 0 ? (
                      <p className="pos-order-archive-muted">No hay pagos registrados.</p>
                    ) : (
                      <ul className="pos-order-archive-lines">
                        {payment.payments.map((entry) => (
                          <li key={entry.id} className="pos-order-archive-line">
                            <div className="erp-card__header">
                              <strong>{entry.payment_method} · {formatQuetzales(entry.amount)}</strong>
                              <Badge status={entry.status === "void" ? "cancelled" : "paid"} label={entry.status === "void" ? "Anulado" : "Pagado"} />
                            </div>
                            <small>{formatServiceTime(entry.created_at)} · {actorLabel(entry.actor_name)}{entry.paid_by_label ? ` · ${entry.paid_by_label}` : ""}</small>
                          </li>
                        ))}
                      </ul>
                    )}
                  </section>
                )}

                <section>
                  <h3>Bitácora</h3>
                  {dossier.events_truncated && (
                    <p className="pos-order-archive-muted">Se muestran los últimos 1000 movimientos.</p>
                  )}
                  {(dossier.events || []).length === 0 ? (
                    <p className="pos-order-archive-muted">Todavía no hay movimientos de servicio.</p>
                  ) : (
                    <ol className="pos-order-archive-events">
                      {(dossier.events || []).map((event) => (
                        <li key={event.id} className="pos-order-archive-event">
                          <span>
                            {eventPhrase(event)}
                            <small style={{ display: "block" }}>{actorLabel(event.actor_name)}</small>
                          </span>
                          <small>{formatServiceTime(event.created_at)}</small>
                        </li>
                      ))}
                    </ol>
                  )}
                </section>
              </>
            )}
          </article>
        )}
      </div>
    </section>
  )
}
