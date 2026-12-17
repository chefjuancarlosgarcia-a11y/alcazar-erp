import { useEffect, useMemo, useState } from "react"
import {
  getCommandCenterActivity,
  getCommandCenterSnapshot
} from "../../services/reportsService"
import {
  buildActivityTimeline,
  buildAlertList,
  resolveOverallStatus,
  trafficLevel
} from "./commandCenterHelpers"

export default function useCommandCenter(recentTasks = []) {
  const [now, setNow] = useState(() => new Date())
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState("")
  const [kpis, setKpis] = useState(null)
  const [executiveReport, setExecutiveReport] = useState(null)
  const [alerts, setAlerts] = useState([])
  const [production, setProduction] = useState(null)
  const [inventory, setInventory] = useState({ out: 0, low: 0 })
  const [hr, setHr] = useState({ late: 0, absences: 0, active: 0 })
  const [costs, setCosts] = useState({
    financialImpact: 0,
    zeroCostRecipes: 0,
    yieldBelowMinimum: 0,
    avgFoodCost: 0
  })
  const [activityTickets, setActivityTickets] = useState([])
  const [activityMovements, setActivityMovements] = useState([])

  useEffect(() => {
    const timer = window.setInterval(() => setNow(new Date()), 30_000)
    return () => window.clearInterval(timer)
  }, [])

  useEffect(() => {
    let mounted = true
    async function load() {
      setLoading(true)
      setError("")
      try {
        const snapshot = await getCommandCenterSnapshot()
        if (!mounted) return
        if (snapshot.error) {
          setError(typeof snapshot.error === "string" ? snapshot.error : "No se pudo cargar el centro de comando.")
        }
        const data = snapshot.data || {}
        setExecutiveReport(data.current ? {
          current: data.current,
          previous: data.previous,
          ranges: data.ranges,
          activeTables: data.activeTables
        } : null)
        setKpis(data.kpis || null)
        setProduction(data.production || null)
        setInventory({
          out: Number(data.inventory?.out || 0),
          low: Number(data.inventory?.low || 0)
        })
        setAlerts(buildAlertList(data.alerts || [], []))
        setHr({
          late: Number(data.hr?.late || 0),
          absences: Number(data.hr?.absences || 0),
          active: Number(data.hr?.active || 0)
        })
        setCosts({
          financialImpact: Number(data.costs?.financialImpact || 0),
          zeroCostRecipes: Number(data.costs?.zeroCostRecipes || 0),
          yieldBelowMinimum: Number(data.costs?.yieldBelowMinimum || 0),
          avgFoodCost: Number(data.costs?.avgFoodCost || 0)
        })
      } catch (loadError) {
        if (!mounted) return
        setError(loadError?.message || "No se pudo cargar el centro de comando.")
      } finally {
        if (mounted) setLoading(false)
      }
    }
    load()
    return () => { mounted = false }
  }, [])

  useEffect(() => {
    if (loading) return undefined
    let mounted = true
    getCommandCenterActivity().then((result) => {
      if (!mounted || result.error) return
      setActivityTickets(result.data?.tickets || [])
      setActivityMovements(result.data?.movements || [])
    }).catch(() => {})
    return () => { mounted = false }
  }, [loading])

  const productionSummary = production?.summary || {}
  const productionActive = Number(productionSummary.pending || 0)
    + Number(productionSummary.inProduction || 0)
    + Number(productionSummary.ready || 0)
  const productionLate = Number(productionSummary.late || 0)
  const productionAvg = Number(production?.averageMinutes || 0)

  const inventoryOut = Number(inventory?.out || 0)
  const inventoryLow = Number(inventory?.low || 0)
  const pendingRequisitions = Number(kpis?.pendingRequisitions || 0)

  const semaphores = trafficLevel(productionSummary, inventory, hr, costs)
  const overallStatus = resolveOverallStatus(alerts, semaphores)
  const activity = useMemo(
    () => buildActivityTimeline(
      { recent: activityTickets },
      { movements: activityMovements },
      recentTasks
    ),
    [activityMovements, activityTickets, recentTasks]
  )

  return {
    now,
    loading,
    error,
    kpis,
    executiveReport,
    alerts,
    hr,
    costs,
    semaphores,
    overallStatus,
    activity,
    productionActive,
    productionLate,
    productionAvg,
    inventoryOut,
    inventoryLow,
    pendingRequisitions
  }
}
