/// REST API & Dashboard Dispatch Class for CrunchCo RushCommand (/api/rushcommand).
Class HolidayRush.REST.Dispatch Extends %CSP.REST
{

Parameter HandleCorsRequest = 1;

Parameter CONTENTTYPE = "application/json";

XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
  <Route Url="/" Method="GET" Call="ServeDashboard"/>
  <Route Url="/health" Method="GET" Call="Health"/>
  <Route Url="/openapi.json" Method="GET" Call="ServeOpenAPI"/>
  <Route Url="/overview" Method="GET" Call="Overview"/>
  <Route Url="/suppliers/kpi" Method="GET" Call="SupplierKPI"/>
  <Route Url="/lots/next-expiring/:itemId" Method="GET" Call="NextExpiringLot"/>
  <Route Url="/lots/expiry-summary" Method="GET" Call="ExpirySummary"/>
  <Route Url="/humidity/status" Method="GET" Call="HumidityStatus"/>
  <Route Url="/humidity/ingest" Method="POST" Call="HumidityIngest"/>
  <Route Url="/humidity/alerts" Method="GET" Call="HumidityAlerts"/>
  <Route Url="/humidity/alerts/:uid/ack" Method="POST" Call="HumidityAlertAck"/>
  <Route Url="/orders/late" Method="GET" Call="LateSalesOrders"/>
  <Route Url="/revenue/by-product" Method="GET" Call="RevenueByProduct"/>
  <Route Url="/setup/bootstrap" Method="POST" Call="Bootstrap"/>
</Routes>
}

ClassMethod ServeFile(path As %String, contentType As %String) As %Status
{
    Set %response.ContentType = contentType
    Set stream = ##class(%Stream.FileCharacter).%New()
    Set sc = stream.LinkToFile(path)
    If $$$ISERR(sc) {
        Set %response.Status = "404 Not Found"
        Write "{""error"":""File not found""}"
        Quit $$$OK
    }
    While 'stream.AtEnd {
        Write stream.Read(32000)
    }
    Quit $$$OK
}

ClassMethod ServeDashboard() As %Status
{
    Quit ..ServeFile("/opt/rushcommand/web/index.html", "text/html; charset=utf-8")
}

ClassMethod ServeOpenAPI() As %Status
{
    Quit ..ServeFile("/opt/rushcommand/docs/openapi.json", "application/json; charset=utf-8")
}

ClassMethod Health() As %Status
{
    Set obj = {
        "status": "ok",
        "service": "CrunchCo RushCommand",
        "namespace": ($Namespace),
        "snapshotDate": (##class(HolidayRush.Analytics.PythonEngine).GetSnapshotDate())
    }
    Write obj.%ToJSON()
    Quit $$$OK
}

ClassMethod Overview() As %Status
{
    Write ##class(HolidayRush.Analytics.PythonEngine).GetOverviewJson()
    Quit $$$OK
}

ClassMethod SupplierKPI() As %Status
{
    Write ##class(HolidayRush.Analytics.PythonEngine).GetSupplierKPIJson()
    Quit $$$OK
}

ClassMethod NextExpiringLot(itemId As %String) As %Status
{
    Set minDays = +$Get(%request.Data("minShelfDays", 1), 21)
    If minDays <= 0 Set minDays = 21
    Write ##class(HolidayRush.Analytics.PythonEngine).GetNextExpiringLotJson(itemId, minDays)
    Quit $$$OK
}

ClassMethod ExpirySummary() As %Status
{
    Write ##class(HolidayRush.Analytics.PythonEngine).GetExpirySummaryJson()
    Quit $$$OK
}

ClassMethod HumidityStatus() As %Status
{
    Write ##class(HolidayRush.Analytics.PythonEngine).GetHumidityStatusJson()
    Quit $$$OK
}

ClassMethod HumidityIngest() As %Status
{
    Set mode = $Get(%request.Data("mode", 1), "")
    Write ##class(HolidayRush.Integration.HumidityMonitor).IngestHumidityJson(mode)
    Quit $$$OK
}

ClassMethod HumidityAlerts() As %Status
{
    Write ##class(HolidayRush.Integration.HumidityMonitor).ListAlertsJson()
    Quit $$$OK
}

ClassMethod HumidityAlertAck(uid As %String) As %Status
{
    Set comment = "Acknowledged by Sam via CrunchCo RushCommand"
    If $IsObject(%request.Content) {
        Try {
            Set body = ##class(%DynamicObject).%FromJSON(%request.Content)
            If body.%IsDefined("comment") Set comment = body.comment
        } Catch ex {}
    }
    Write ##class(HolidayRush.Integration.HumidityMonitor).AcknowledgeAlertJson(uid, comment)
    Quit $$$OK
}

ClassMethod LateSalesOrders() As %Status
{
    Set limit = +$Get(%request.Data("limit", 1), 50)
    If limit <= 0 Set limit = 50
    Write ##class(HolidayRush.Analytics.PythonEngine).GetLateSalesOrdersJson(limit)
    Quit $$$OK
}

ClassMethod RevenueByProduct() As %Status
{
    Write ##class(HolidayRush.Analytics.PythonEngine).GetRevenueByProductJson()
    Quit $$$OK
}

ClassMethod Bootstrap() As %Status
{
    Write ##class(HolidayRush.Analytics.Setup).BootstrapJson()
    Quit $$$OK
}

}
