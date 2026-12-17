/// InterSystems BI / SCO Business KPI: Supplier On-Time Delivery Performance.
Class HolidayRush.Analytics.SupplierOTIFKPI Extends %DeepSee.KPI
{

Parameter DOMAIN = "HolidayRush";

XData KPI [ XMLNamespace = "http://www.intersystems.com/deepsee/kpi" ]
{
<kpi name="HolidayRush/SupplierOTIF" displayName="Supplier On-Time Delivery KPI" sourceType="manual">
  <property name="OnTimePct" displayName="On-Time %" columnNo="1"/>
  <property name="Delivered" displayName="Delivered" columnNo="2"/>
  <property name="LateCount" displayName="Late Shipments" columnNo="3"/>
  <property name="AvgLateDays" displayName="Avg Late Days" columnNo="4"/>
</kpi>
}

Method %OnLoadKPI() As %Status
{
    Set json = ##class(HolidayRush.Analytics.PythonEngine).GetSupplierKPIJson()
    Set obj = ##class(%DynamicObject).%FromJSON(json)
    Set iter = obj.suppliers.%GetIterator()
    Set n = 0
    While iter.%GetNext(.key, .sup) {
        Set n = n + 1
        Set ..%seriesNames(n) = sup.supplierName
        Set ..%data(n, "OnTimePct") = sup.onTimePct
        Set ..%data(n, "Delivered") = sup.delivered
        Set ..%data(n, "LateCount") = sup.late
        Set ..%data(n, "AvgLateDays") = sup.avgLateDays
    }
    Set ..%seriesCount = n
    Quit $$$OK
}

}
