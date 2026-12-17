/// InterSystems BI / SCO Business KPI: Warehouse Zone Humidity & Alert Risk.
Class HolidayRush.Analytics.WarehouseHumidityKPI Extends %DeepSee.KPI
{

Parameter DOMAIN = "HolidayRush";

XData KPI [ XMLNamespace = "http://www.intersystems.com/deepsee/kpi" ]
{
<kpi name="HolidayRush/WarehouseHumidity" displayName="Warehouse Zone Humidity KPI" sourceType="manual">
  <property name="ZoneHumidityPct" displayName="Current RH %" columnNo="1"/>
  <property name="MaxHumidityPct" displayName="Threshold RH %" columnNo="2"/>
  <property name="DewPointC" displayName="Dew Point C" columnNo="3"/>
  <property name="AtRiskLots" displayName="At-Risk Lots" columnNo="4"/>
</kpi>
}

Method %OnLoadKPI() As %Status
{
    Set json = ##class(HolidayRush.Analytics.PythonEngine).GetHumidityStatusJson()
    Set obj = ##class(%DynamicObject).%FromJSON(json)
    Set iter = obj.zones.%GetIterator()
    Set n = 0
    While iter.%GetNext(.key, .z) {
        Set n = n + 1
        Set ..%seriesNames(n) = z.zoneId _ " - " _ z.name
        Set ..%data(n, "ZoneHumidityPct") = z.currentHumidityPct
        Set ..%data(n, "MaxHumidityPct") = z.maxHumidityPct
        Set ..%data(n, "DewPointC") = z.dewPointC
        Set ..%data(n, "AtRiskLots") = z.atRiskLots
    }
    Set ..%seriesCount = n
    Quit $$$OK
}

}
