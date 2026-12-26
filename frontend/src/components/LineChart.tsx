import { LineChart as LineSeries } from 'echarts/charts'
import { AriaComponent, GridComponent, TooltipComponent } from 'echarts/components'
import { init, use as registerModules } from 'echarts/core'
import { SVGRenderer } from 'echarts/renderers'
import { useEffect, useRef } from 'react'

import { useTheme } from '../hooks/theme'

registerModules([LineSeries, GridComponent, TooltipComponent, AriaComponent, SVGRenderer])

export interface LineChartProps {
  description: string
  unit: string
  /** A null value is a missing observation and is drawn as a gap. */
  points: { date: string; value: number | null }[]
}

const formatDate = (date: string) =>
  new Date(date).toLocaleDateString('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' })

export default function LineChart({ description, unit, points }: LineChartProps) {
  const container = useRef<HTMLDivElement>(null)
  const { theme } = useTheme()

  useEffect(() => {
    const element = container.current
    if (!element) return
    const styles = getComputedStyle(element)
    const token = (name: string) => styles.getPropertyValue(name).trim()
    const text = { color: token('--text-muted'), fontFamily: token('--font'), fontSize: 12 }

    const chart = init(element, null, { renderer: 'svg' })
    chart.setOption({
      animation: false,
      aria: { enabled: true, label: { description } },
      grid: { left: 0, right: 16, top: 28, bottom: 0, containLabel: true },
      tooltip: {
        trigger: 'axis',
        backgroundColor: token('--surface'),
        borderColor: token('--border'),
        textStyle: { ...text, color: token('--text') },
        axisPointer: { lineStyle: { color: token('--text-muted'), type: 'solid' } },
        valueFormatter: (value: unknown) =>
          typeof value === 'number' ? `${value.toFixed(1)} ${unit}` : 'No measurement',
      },
      xAxis: {
        type: 'category',
        boundaryGap: false,
        data: points.map((point) => formatDate(point.date)),
        axisLabel: { ...text, hideOverlap: true },
        axisLine: { lineStyle: { color: token('--border') } },
        axisTick: { show: false },
      },
      yAxis: {
        type: 'value',
        name: unit,
        nameTextStyle: { ...text, align: 'right' },
        scale: true,
        axisLabel: text,
        splitLine: { lineStyle: { color: token('--border') } },
      },
      series: [
        {
          type: 'line',
          data: points.map((point) => point.value),
          connectNulls: false,
          symbol: 'circle',
          // Always marked: a reading between two missing days has no line segment.
          showAllSymbol: true,
          symbolSize: 5,
          lineStyle: { width: 2, cap: 'round', join: 'round' },
          itemStyle: { color: token('--accent') },
        },
      ],
    })

    const observer = new ResizeObserver(() => chart.resize())
    observer.observe(element)
    return () => {
      observer.disconnect()
      chart.dispose()
    }
  }, [description, points, theme, unit])

  return <div ref={container} className="chart" />
}
